import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:camera/camera.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:image/image.dart' as img;
import 'package:image_picker/image_picker.dart' show ImagePicker, ImageSource;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tflite_flutter/tflite_flutter.dart';

void main() {
  runApp(
    MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xFFE33826)),
        scaffoldBackgroundColor: const Color(0xFFFFF8F4),
        appBarTheme: const AppBarTheme(
          backgroundColor: Color(0xFFFFF8F4),
          surfaceTintColor: Colors.transparent,
        ),
      ),
      home: const FoodCameraPage(),
    ),
  );
}

class FoodCameraPage extends StatefulWidget {
  const FoodCameraPage({super.key});

  @override
  State<FoodCameraPage> createState() => _FoodCameraPageState();
}

class _FoodCameraPageState extends State<FoodCameraPage>
    with WidgetsBindingObserver {
  static const _historyKey = 'vnfood.recognition_history.v1';
  static const _historyLimit = 20;

  final _imagePicker = ImagePicker();
  final _preferences = SharedPreferencesAsync();
  CameraController? _camera;
  XFile? _photo;
  Future<String>? _prediction;
  String? _cameraError;
  bool _openingCamera = true;
  bool _takingPhoto = false;
  bool _pickingPhoto = false;
  bool _settingFlash = false;

  late final Future<Map<String, dynamic>> _recipes = _loadRecipes();

  late final Future<List<String>> _labels = _loadLabels();

  Future<List<String>> _loadLabels() async {
    final source = await rootBundle.loadString('assets/data/labels.json');
    final rows = (jsonDecode(source) as Map<String, dynamic>)['labels'] as List;
    final byId = {
      for (final row in rows.cast<Map<String, dynamic>>())
        row['class_id'] as int: row['dish_code'] as String,
    };
    if (rows.length != 32 ||
        byId.length != 32 ||
        !List.generate(32, byId.containsKey).every((exists) => exists)) {
      throw const FormatException('labels.json cần đủ 32 mã lớp từ 0 đến 31.');
    }
    return [for (var id = 0; id < 32; id++) byId[id]!];
  }

  Future<String> _recognize(String photoPath) async {
    try {
      final labels = await _labels;
      final data = await rootBundle.load(
        'assets/models/vnfood_resnet18.tflite',
      );
      final bytes = data.buffer.asUint8List(
        data.offsetInBytes,
        data.lengthInBytes,
      );
      final (classId, photoHash) = await compute(_predictClass, (
      photoPath,
      bytes,
      ));
      final code = labels[classId];
      debugPrint('VNFood photo SHA-256: $photoHash');
      debugPrint('VNFood dish_code: $code');
      await _recordRecognition(code);
      return code;
    } catch (error, stackTrace) {
      debugPrint('VNFood inference: $error\n$stackTrace');
      rethrow;
    }
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _openCamera();
    if (Platform.isAndroid) {
      _restorePickedPhoto();
    }
  }

  Future<Map<String, dynamic>> _loadRecipes() async {
    final source = await rootBundle.loadString('assets/data/recipes.json');
    return jsonDecode(source) as Map<String, dynamic>;
  }

  Future<void> _openCamera() async {
    setState(() {
      _openingCamera = true;
      _cameraError = null;
    });

    CameraController? controller;

    try {
      final cameras = await availableCameras();
      if (cameras.isEmpty) {
        if (mounted) {
          setState(() {
            _openingCamera = false;
            _cameraError = 'Thiết bị chưa có camera khả dụng.';
          });
        }
        return;
      }

      final camera = cameras.firstWhere(
            (camera) => camera.lensDirection == CameraLensDirection.back,
        orElse: () => cameras.first,
      );

      controller = CameraController(
        camera,
        ResolutionPreset.high,
        enableAudio: false,
      );
      await controller.initialize();
      try {
        await controller.setFlashMode(FlashMode.off);
      } on CameraException catch (error) {
        debugPrint('VNFood flash setup: ${error.code}');
      }

      if (!mounted) {
        await controller.dispose();
        return;
      }

      setState(() {
        _camera = controller;
        _openingCamera = false;
      });
    } on CameraException catch (error) {
      await controller?.dispose();
      if (!mounted) return;

      setState(() {
        _openingCamera = false;
        _cameraError = error.code.startsWith('CameraAccess')
            ? 'Hãy cấp quyền Camera trong Cài đặt rồi bấm Thử lại.'
            : 'Không mở được camera. Hãy thử lại.';
      });
    }
  }

  Future<void> _takePhoto() async {
    final camera = _camera;
    if (camera == null || _takingPhoto || _pickingPhoto || _settingFlash)
      return;

    setState(() => _takingPhoto = true);

    try {
      final photo = await camera.takePicture();
      await _turnOffTorch();
      _showPhoto(photo);
    } on CameraException {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Chụp ảnh thất bại. Hãy thử lại.')),
      );
    } finally {
      if (mounted) {
        setState(() => _takingPhoto = false);
      }
    }
  }

  void _showPhoto(XFile photo) {
    if (!mounted) return;
    final prediction = _recognize(photo.path);
    setState(() {
      _photo = photo;
      _prediction = prediction;
    });
  }

  Future<void> _restorePickedPhoto() async {
    setState(() => _pickingPhoto = true);
    try {
      final response = await _imagePicker.retrieveLostData();
      if (response.exception != null) throw response.exception!;
      final photos = response.files;
      final photo = photos != null && photos.isNotEmpty
          ? photos.first
          : response.file;
      if (photo != null) _showPhoto(photo);
    } on PlatformException catch (error) {
      _showPickerError(error);
    } finally {
      if (mounted) setState(() => _pickingPhoto = false);
    }
  }

  Future<void> _pickPhoto() async {
    if (_takingPhoto || _pickingPhoto || _settingFlash) return;
    setState(() => _pickingPhoto = true);
    try {
      await _turnOffTorch();
      if (!mounted) return;
      // Leave size and quality unspecified so the plugin can keep original bytes.
      final photo = await _imagePicker.pickImage(
        source: ImageSource.gallery,
        requestFullMetadata: false,
      );
      if (photo != null) _showPhoto(photo);
    } on PlatformException catch (error) {
      _showPickerError(error);
    } finally {
      if (mounted) setState(() => _pickingPhoto = false);
    }
  }

  void _showPickerError(PlatformException error) {
    debugPrint('VNFood image picker: $error');
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('Không mở được ảnh. Hãy thử ảnh khác.')),
    );
  }

  Future<List<_HistoryEntry>> _readHistory() async {
    final saved = await _preferences.getStringList(_historyKey) ?? [];
    return [
      for (final value in saved)
        if (_HistoryEntry.decode(value) case final entry?) entry,
    ];
  }

  Future<void> _recordRecognition(String dishCode) async {
    try {
      final history = await _readHistory();
      final entry = _HistoryEntry(dishCode, DateTime.now());
      await _preferences.setStringList(_historyKey, [
        entry.encode(),
        for (final item in history.take(_historyLimit - 1)) item.encode(),
      ]);
    } catch (error) {
      debugPrint('VNFood history write: $error');
    }
  }

  void _showHistory() {
    unawaited(_turnOffTorch());
    final history = _readHistory();
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (pageContext) => Scaffold(
          appBar: AppBar(title: const Text('Lịch sử nhận diện')),
          body: SafeArea(
            child: FutureBuilder<List<_HistoryEntry>>(
              future: history,
              builder: (context, snapshot) {
                if (snapshot.hasError) {
                  return const Center(child: Text('Không đọc được lịch sử.'));
                }
                final entries = snapshot.data;
                if (entries == null) {
                  return const Center(child: CircularProgressIndicator());
                }
                if (entries.isEmpty) {
                  return const Center(
                    child: Padding(
                      padding: EdgeInsets.all(24),
                      child: Text(
                        'Kết quả sẽ xuất hiện sau khi bạn nhận diện món ăn.',
                        textAlign: TextAlign.center,
                      ),
                    ),
                  );
                }
                return ListView.separated(
                  padding: const EdgeInsets.symmetric(vertical: 12),
                  itemCount: entries.length,
                  separatorBuilder: (context, index) =>
                  const Divider(height: 1, indent: 20, endIndent: 20),
                  itemBuilder: (context, index) {
                    final entry = entries[index];
                    return ListTile(
                      contentPadding: const EdgeInsets.symmetric(
                        horizontal: 20,
                      ),
                      title: Text(_dishNames[entry.dishCode] ?? entry.dishCode),
                      subtitle: Text(entry.displayTime),
                      trailing: const Icon(Icons.chevron_right),
                      onTap: () => _showHistoryEntry(pageContext, entry),
                    );
                  },
                );
              },
            ),
          ),
        ),
      ),
    );
  }

  void _showHistoryEntry(BuildContext pageContext, _HistoryEntry entry) {
    showModalBottomSheet<void>(
      context: pageContext,
      showDragHandle: true,
      builder: (sheetContext) => SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(24, 4, 24, 28),
          child: FutureBuilder<Map<String, dynamic>>(
            future: _recipes,
            builder: (context, snapshot) {
              final recipe = snapshot.data?[entry.dishCode];
              final theme = Theme.of(context);

              return SizedBox(
                width: double.infinity,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: [
                    Text(
                      _dishNames[entry.dishCode] ?? entry.dishCode,
                      textAlign: TextAlign.center,
                      style: theme.textTheme.titleLarge?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(height: 8),
                    Text(
                      'Dự đoán lúc ${entry.displayTime}',
                      textAlign: TextAlign.center,
                      style: theme.textTheme.bodyMedium?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                    if (snapshot.hasError)
                      const Text(
                        'Không tải được dữ liệu công thức.',
                        textAlign: TextAlign.center,
                      ),
                    if (recipe is Map<String, dynamic>) ...[
                      const SizedBox(height: 16),
                      FilledButton.tonalIcon(
                        icon: const Icon(Icons.menu_book_outlined),
                        label: const Text('Xem công thức'),
                        onPressed: () {
                          Navigator.of(sheetContext).pop();
                          _showRecipe(recipe);
                        },
                      ),
                    ],
                  ],
                ),
              );
            },
          ),
        ),
      ),
    );
  }

  void _showRecipe(Map<String, dynamic> recipe, {XFile? photo}) {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (context) =>
            _RecipePage(recipe: recipe, photoPath: photo?.path),
      ),
    );
  }

  Future<void> _toggleTorch() async {
    final camera = _camera;
    if (camera == null || _settingFlash || _takingPhoto || _pickingPhoto)
      return;

    setState(() => _settingFlash = true);
    try {
      final turnOn = camera.value.flashMode != FlashMode.torch;
      await camera.setFlashMode(turnOn ? FlashMode.torch : FlashMode.off);
      if (turnOn &&
          WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed) {
        await _turnOffTorch();
      }
    } on CameraException catch (error) {
      debugPrint('VNFood flash: ${error.code}');
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Không bật hoặc tắt được đèn flash.')),
      );
    } finally {
      if (mounted) setState(() => _settingFlash = false);
    }
  }

  Future<void> _turnOffTorch() async {
    final camera = _camera;
    if (camera == null || camera.value.flashMode != FlashMode.torch) return;

    try {
      await camera.setFlashMode(FlashMode.off);
      if (mounted) setState(() {});
    } on CameraException catch (error) {
      debugPrint('VNFood flash off: ${error.code}');
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.inactive ||
        state == AppLifecycleState.paused) {
      unawaited(_turnOffTorch());
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _camera?.dispose();
    super.dispose();
  }

  void _returnToCamera() {
    setState(() {
      _photo = null;
      _prediction = null;
    });
  }

  Widget _buildViewfinder(BuildContext context, XFile? photo) {
    final camera = _camera;
    final showGuides = photo == null && camera != null && !_openingCamera;
    Widget content;

    if (photo != null) {
      content = Image.file(
        File(photo.path),
        fit: BoxFit.contain,
        errorBuilder: (context, error, stackTrace) => const Center(
          child: Icon(
            Icons.broken_image_outlined,
            color: Colors.white,
            size: 36,
          ),
        ),
      );
    } else if (_openingCamera) {
      content = const Center(
        child: CircularProgressIndicator(color: Colors.white),
      );
    } else if (camera == null) {
      content = Center(
        child: Padding(
          padding: const EdgeInsets.all(20),
          child: Text(
            _cameraError ?? 'Camera chưa sẵn sàng.',
            textAlign: TextAlign.center,
            style: const TextStyle(color: Colors.white),
          ),
        ),
      );
    } else {
      final cameraAspect = camera.value.aspectRatio;
      final previewAspect =
      MediaQuery.orientationOf(context) == Orientation.landscape
          ? cameraAspect
          : 1 / cameraAspect;
      content = FittedBox(
        fit: BoxFit.cover,
        child: SizedBox(
          width: 480,
          height: 480 / previewAspect,
          child: CameraPreview(camera),
        ),
      );
    }

    return LayoutBuilder(
      builder: (context, constraints) {
        final width = math.min(
          constraints.maxWidth,
          constraints.maxHeight * 0.85,
        );
        final height = math.min(constraints.maxHeight, width * 4 / 3);

        return Center(
          child: SizedBox(
            width: width,
            height: height,
            child: ClipRRect(
              borderRadius: BorderRadius.circular(36),
              child: ColoredBox(
                color: const Color(0xFF211A18),
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    content,
                    if (showGuides) ...[
                      const IgnorePointer(
                        child: CustomPaint(painter: _ViewfinderCorners()),
                      ),
                      if (height >= 210)
                        const Positioned(
                          left: 14,
                          right: 14,
                          bottom: 14,
                          child: Center(
                            child: DecoratedBox(
                              decoration: BoxDecoration(
                                color: Color(0x99000000),
                                borderRadius: BorderRadius.all(
                                  Radius.circular(28),
                                ),
                              ),
                              child: Padding(
                                padding: EdgeInsets.symmetric(
                                  horizontal: 14,
                                  vertical: 9,
                                ),
                                child: Text(
                                  'Đưa món ăn vào giữa khung hình',
                                  textAlign: TextAlign.center,
                                  style: TextStyle(
                                    color: Colors.white,
                                    fontSize: 13,
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                    ],
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _buildActions({
    required bool showingPhoto,
    required bool recognizing,
    required Map<String, dynamic>? recipe,
  }) {
    final disabled =
        _takingPhoto || _pickingPhoto || _settingFlash || recognizing;
    final torchOn = _camera?.value.flashMode == FlashMode.torch;
    final cameraAction = showingPhoto
        ? _returnToCamera
        : (_camera == null ? _openCamera : _takePhoto);
    final cameraLabel = showingPhoto
        ? 'Chụp lại'
        : (_cameraError != null ? 'Thử lại' : 'Chụp ảnh');

    return Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        Expanded(
          child: _CaptureAction(
            label: 'Thư viện',
            tooltip: 'Chọn ảnh từ thư viện',
            icon: Icons.photo_library_outlined,
            onPressed: disabled ? null : _pickPhoto,
          ),
        ),
        Expanded(
          child: _CaptureAction(
            label: cameraLabel,
            icon: Icons.camera_alt_rounded,
            onPressed: disabled || (_openingCamera && !showingPhoto)
                ? null
                : cameraAction,
            primary: true,
            loading: _takingPhoto,
          ),
        ),
        Expanded(
          child: showingPhoto
              ? (recipe == null
              ? const SizedBox.shrink()
              : _CaptureAction(
            label: 'Công thức',
            tooltip: 'Xem nguyên liệu và cách làm',
            icon: Icons.menu_book_rounded,
            onPressed: disabled
                ? null
                : () => _showRecipe(recipe, photo: _photo),
          ))
              : _CaptureAction(
            label: 'Đèn flash',
            tooltip: torchOn ? 'Tắt đèn flash' : 'Bật đèn flash',
            icon: torchOn
                ? Icons.flash_on_rounded
                : Icons.flash_off_rounded,
            onPressed: disabled || _camera == null ? null : _toggleTorch,
          ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final photo = _photo;
    final prediction = _prediction;
    final textTheme = Theme.of(context).textTheme;
    final colors = Theme.of(context).colorScheme;

    return FutureBuilder<String>(
      key: ObjectKey(prediction),
      future: prediction,
      builder: (context, snapshot) {
        final recognizing =
            photo != null && snapshot.connectionState != ConnectionState.done;
        final dishCode = recognizing ? null : snapshot.data;

        return FutureBuilder<Map<String, dynamic>>(
          future: dishCode == null ? null : _recipes,
          builder: (context, recipeSnapshot) {
            final entry = dishCode == null
                ? null
                : recipeSnapshot.data?[dishCode];
            final recipe = entry is Map<String, dynamic> ? entry : null;

            return Scaffold(
              body: SafeArea(
                child: Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 520),
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(20, 18, 20, 16),
                      child: Column(
                        children: [
                          Row(
                            mainAxisAlignment: MainAxisAlignment.spaceBetween,
                            children: [
                              SizedBox(
                                width: 48,
                                child: Align(
                                  alignment: Alignment.centerLeft,
                                  child: ClipRRect(
                                    borderRadius: BorderRadius.circular(13),
                                    child: Image.asset(
                                      'assets/brand/vnfood_logo.png',
                                      width: 42,
                                      height: 42,
                                      excludeFromSemantics: true,
                                    ),
                                  ),
                                ),
                              ),
                              SizedBox(
                                width: 48,
                                child: IconButton(
                                  tooltip: 'Lịch sử nhận diện',
                                  icon: const Icon(
                                    Icons.history_rounded,
                                    size: 28,
                                  ),
                                  onPressed:
                                  recognizing ||
                                      _takingPhoto ||
                                      _pickingPhoto ||
                                      _settingFlash
                                      ? null
                                      : _showHistory,
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 8),
                          Text(
                            'VNFood',
                            textAlign: TextAlign.center,
                            style: textTheme.headlineLarge?.copyWith(
                              fontWeight: FontWeight.w800,
                              color: colors.onSurface,
                            ),
                          ),
                          const SizedBox(height: 3),
                          Text(
                            'Nhận diện món ăn Việt qua hình ảnh',
                            textAlign: TextAlign.center,
                            style: textTheme.bodyMedium?.copyWith(
                              color: colors.onSurfaceVariant,
                            ),
                          ),
                          const SizedBox(height: 14),
                          Expanded(child: _buildViewfinder(context, photo)),
                          if (photo != null) ...[
                            const SizedBox(height: 12),
                            Semantics(
                              liveRegion: true,
                              child: Text(
                                snapshot.hasError
                                    ? 'Không nhận diện được ảnh. Hãy thử ảnh khác.'
                                    : (_dishNames[dishCode] ??
                                    dishCode ??
                                    'Đang nhận diện…'),
                                textAlign: TextAlign.center,
                                style: dishCode == null
                                    ? textTheme.bodyMedium
                                    : textTheme.titleLarge?.copyWith(
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                            ),
                            if (recipeSnapshot.hasError)
                              const Text('Không tải được dữ liệu công thức.'),
                          ],
                          const SizedBox(height: 14),
                          _buildActions(
                            showingPhoto: photo != null,
                            recognizing: recognizing,
                            recipe: recipe,
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            );
          },
        );
      },
    );
  }
}

class _RecipePage extends StatelessWidget {
  const _RecipePage({required this.recipe, this.photoPath});

  final Map<String, dynamic> recipe;
  final String? photoPath;

  static const _brick = Color(0xFFB53A2C);
  static const _border = Color(0xFFEAE0D5);
  static const _muted = Color(0xFF655852);

  @override
  Widget build(BuildContext context) {
    final name = recipe['name_vi'] as String;
    final ingredients = List<String>.from(recipe['ingredients'] as List);
    final steps = List<String>.from(recipe['steps'] as List);
    final variant = (recipe['variant'] as String?)?.trim();
    final servings = recipe['servings'];
    final source = (recipe['source'] as String?)?.trim();
    final photoPath = this.photoPath;

    return Scaffold(
      appBar: AppBar(title: Text(name)),
      body: SafeArea(
        top: false,
        child: ListView(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 20),
          children: [
            if (photoPath != null) ...[
              ClipRRect(
                borderRadius: BorderRadius.circular(16),
                child: Stack(
                  children: [
                    AspectRatio(
                      aspectRatio: 1.95,
                      child: Image.file(
                        File(photoPath),
                        fit: BoxFit.cover,
                        errorBuilder: (context, error, stackTrace) =>
                        const ColoredBox(
                          color: Color(0xFFF3E7DE),
                          child: Center(
                            child: Icon(Icons.broken_image_outlined),
                          ),
                        ),
                      ),
                    ),
                    const Positioned(
                      top: 12,
                      left: 12,
                      right: 12,
                      child: Align(
                        alignment: Alignment.centerLeft,
                        child: Chip(
                          avatar: Icon(Icons.auto_awesome, color: _brick),
                          label: Text('Đã nhận diện'),
                          backgroundColor: Color(0xFFFFF8F4),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 12),
            ],
            if (servings != null ||
                (variant != null && variant.isNotEmpty)) ...[
              Wrap(
                spacing: 8,
                runSpacing: 4,
                children: [
                  if (servings != null)
                    Chip(
                      avatar: const Icon(Icons.people_outline, color: _brick),
                      label: Text('$servings phần ăn'),
                      backgroundColor: const Color(0xFFFFE7DF),
                      side: BorderSide.none,
                    ),
                  if (variant != null && variant.isNotEmpty)
                    Chip(
                      avatar: const Icon(Icons.restaurant, color: _muted),
                      label: Text(variant),
                      backgroundColor: const Color(0xFFF3E7DE),
                      side: BorderSide.none,
                    ),
                ],
              ),
              const SizedBox(height: 14),
            ],
            _card(
              context,
              icon: Icons.restaurant_menu_rounded,
              title: 'Nguyên liệu (${ingredients.length})',
              children: [
                for (final ingredient in ingredients) _ingredient(ingredient),
              ],
            ),
            const SizedBox(height: 16),
            _card(
              context,
              icon: Icons.soup_kitchen_outlined,
              title: 'Cách làm (${steps.length} bước)',
              children: [
                for (var i = 0; i < steps.length; i++) ...[
                  if (i > 0) const Divider(height: 1, color: _border),
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 12),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        CircleAvatar(
                          radius: 14,
                          backgroundColor: _brick,
                          foregroundColor: Colors.white,
                          child: Text('${i + 1}'),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Text(
                            steps[i],
                            style: const TextStyle(fontSize: 16, height: 1.45),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ],
            ),
            if (source != null && source.isNotEmpty)
              Padding(
                padding: const EdgeInsets.fromLTRB(4, 16, 4, 0),
                child: Text(
                  'Nguồn: $source',
                  style: const TextStyle(color: _muted, fontSize: 13),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _ingredient(String text) {
    final (name, amount) = _splitIngredient(text);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            flex: 3,
            child: Text(
              name,
              style: const TextStyle(fontWeight: FontWeight.w600),
            ),
          ),
          if (amount != null)
            Flexible(
              flex: 2,
              child: Padding(
                padding: const EdgeInsets.only(left: 12),
                child: Text(
                  amount,
                  textAlign: TextAlign.end,
                  style: const TextStyle(
                    color: _brick,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _card(
      BuildContext context, {
        required IconData icon,
        required String title,
        required List<Widget> children,
      }) {
    return Card(
      margin: EdgeInsets.zero,
      elevation: 0,
      color: Colors.white,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(18),
        side: const BorderSide(color: _border),
      ),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 16, 14, 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(icon, color: _brick),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    title,
                    style: Theme.of(context).textTheme.titleLarge
                        ?.copyWith(fontWeight: FontWeight.w700),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 6),
            ...children,
          ],
        ),
      ),
    );
  }
}

final _ingredientAmount = RegExp(
  r'^(?<amount>(?:một ít|một nhúm|vài|'
  r'\d+(?:[.,/]\d+)?(?:\s*[-–]\s*\d+(?:[.,/]\d+)?)?'
  r'(?:\s*(?:kg|gr|g|ml|lít|l|thìa canh|thìa cà phê|muỗng canh|'
  r'muỗng cà phê|thìa|muỗng|chén|bát|cốc|gói|bó|miếng|'
  r'quả|trái|củ|nhánh|cây|tép|con|chiếc|cái|ổ|lá|đòn))?))'
  r'\s+(?<name>.+)$',
  caseSensitive: false,
);

(String, String?) _splitIngredient(String text) {
  final trimmed = text.trim();
  final match = _ingredientAmount.firstMatch(trimmed);
  final name = match?.namedGroup('name') ?? trimmed;
  final displayName = name.isEmpty
      ? name
      : name[0].toUpperCase() + name.substring(1);
  return (displayName, match?.namedGroup('amount'));
}

class _HistoryEntry {
  const _HistoryEntry(this.dishCode, this.time);

  final String dishCode;
  final DateTime time;

  String encode() => jsonEncode({
    'dish_code': dishCode,
    'time_ms': time.millisecondsSinceEpoch,
  });

  static _HistoryEntry? decode(String value) {
    try {
      final data = jsonDecode(value);
      if (data is Map<String, dynamic> &&
          data['dish_code'] is String &&
          data['time_ms'] is int) {
        return _HistoryEntry(
          data['dish_code'] as String,
          DateTime.fromMillisecondsSinceEpoch(data['time_ms'] as int),
        );
      }
    } on FormatException {
      return null;
    }
    return null;
  }

  String get displayTime {
    final local = time.toLocal();
    String twoDigits(int value) => value.toString().padLeft(2, '0');
    return '${twoDigits(local.hour)}:${twoDigits(local.minute)}'
        ' · ${twoDigits(local.day)}/${twoDigits(local.month)}/${local.year}';
  }
}

class _CaptureAction extends StatelessWidget {
  const _CaptureAction({
    required this.label,
    required this.icon,
    required this.onPressed,
    this.tooltip,
    this.primary = false,
    this.loading = false,
  });

  final String label;
  final IconData icon;
  final VoidCallback? onPressed;
  final String? tooltip;
  final bool primary;
  final bool loading;

  @override
  Widget build(BuildContext context) {
    final symbol = loading
        ? const SizedBox.square(
      dimension: 24,
      child: CircularProgressIndicator(strokeWidth: 2),
    )
        : Icon(icon);

    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (primary)
            IconButton.filled(
              tooltip: tooltip ?? label,
              iconSize: 36,
              style: IconButton.styleFrom(
                fixedSize: const Size.square(74),
                backgroundColor: const Color(0xFFD83B2A),
                foregroundColor: Colors.white,
              ),
              onPressed: onPressed,
              icon: symbol,
            )
          else
            IconButton.filledTonal(
              tooltip: tooltip ?? label,
              iconSize: 27,
              style: IconButton.styleFrom(fixedSize: const Size.square(54)),
              onPressed: onPressed,
              icon: symbol,
            ),
          const SizedBox(height: 6),
          Text(
            label,
            textAlign: TextAlign.center,
            style: Theme.of(context).textTheme.labelMedium,
          ),
        ],
      ),
    );
  }
}

class _ViewfinderCorners extends CustomPainter {
  const _ViewfinderCorners();

  @override
  void paint(Canvas canvas, Size size) {
    final bounds = Rect.fromLTRB(
      size.width * 0.16,
      size.height * 0.20,
      size.width * 0.84,
      size.height * 0.78,
    );
    final arm = math.min(32.0, bounds.shortestSide * 0.22);
    final bend = math.min(12.0, arm * 0.5);
    final l = bounds.left;
    final t = bounds.top;
    final r = bounds.right;
    final b = bounds.bottom;
    final lines = Path()
      ..moveTo(l, t + arm)
      ..lineTo(l, t + bend)
      ..quadraticBezierTo(l, t, l + bend, t)
      ..lineTo(l + arm, t)
      ..moveTo(r - arm, t)
      ..lineTo(r - bend, t)
      ..quadraticBezierTo(r, t, r, t + bend)
      ..lineTo(r, t + arm)
      ..moveTo(l, b - arm)
      ..lineTo(l, b - bend)
      ..quadraticBezierTo(l, b, l + bend, b)
      ..lineTo(l + arm, b)
      ..moveTo(r - arm, b)
      ..lineTo(r - bend, b)
      ..quadraticBezierTo(r, b, r, b - bend)
      ..lineTo(r, b - arm);

    final stroke = Paint()
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round
      ..strokeWidth = 5
      ..color = Colors.black38;
    canvas.drawPath(lines, stroke);
    stroke
      ..strokeWidth = 3
      ..color = Colors.white;
    canvas.drawPath(lines, stroke);
  }

  @override
  bool shouldRepaint(covariant _ViewfinderCorners oldDelegate) => false;
}

const _dishNames = {
  'banh-beo': 'Bánh bèo',
  'banh-bot-loc': 'Bánh bột lọc',
  'banh-can': 'Bánh căn',
  'banh-canh': 'Bánh canh',
  'banh-chung': 'Bánh chưng',
  'banh-cuon': 'Bánh cuốn',
  'banh-duc': 'Bánh đúc',
  'banh-gio': 'Bánh giò',
  'banh-hoi': 'Bánh hỏi',
  'banh-khot': 'Bánh khọt',
  'banh-mi': 'Bánh mì',
  'banh-mi-chao': 'Bánh mì chảo',
  'banh-tet': 'Bánh tét',
  'banh-trang-nuong': 'Bánh tráng nướng',
  'banh-xeo': 'Bánh xèo',
  'bo-la-lot': 'Bò lá lốt',
  'bun-bo-hue': 'Bún bò Huế',
  'bun-dau-mam-tom': 'Bún đậu mắm tôm',
  'bun-mam': 'Bún mắm',
  'bun-rieu': 'Bún riêu',
  'bun-thit-nuong': 'Bún thịt nướng',
  'ca-kho-to': 'Cá kho tộ',
  'canh-chua': 'Canh chua',
  'cao-lau': 'Cao lầu',
  'chao-long': 'Cháo lòng',
  'com-tam': 'Cơm tấm',
  'goi-cuon': 'Gỏi cuốn',
  'hu-tieu': 'Hủ tiếu',
  'mi-quang': 'Mì Quảng',
  'nem-chua': 'Nem chua',
  'pho': 'Phở',
  'xoi-xeo': 'Xôi xéo',
};

(int, String) _predictClass((String, Uint8List) request) {
  final (photoPath, modelBytes) = request;
  final photoBytes = File(photoPath).readAsBytesSync();
  final photoHash = sha256.convert(photoBytes).toString();
  final input = _preparePhoto(photoBytes);
  final options = InterpreterOptions()
    ..threads = math.min(4, Platform.numberOfProcessors);
  try {
    final interpreter = Interpreter.fromBuffer(modelBytes, options: options);
    try {
      final inputTensor = interpreter.getInputTensor(0);
      final outputTensor = interpreter.getOutputTensor(0);
      if (inputTensor.type != TensorType.float32 ||
          !listEquals(inputTensor.shape, [1, 224, 224, 3]) ||
          outputTensor.type != TensorType.float32 ||
          !listEquals(outputTensor.shape, [1, 32])) {
        throw const FormatException(
          'Kích thước tensor khác bản ResNet-18 đã xuất.',
        );
      }

      final scores = Float32List(32);
      interpreter.run(input.buffer.asUint8List(), scores.buffer);
      if (scores.any((score) => !score.isFinite)) {
        throw const FormatException('Điểm dự đoán không hợp lệ.');
      }

      var bestId = 0;
      for (var id = 1; id < scores.length; id++) {
        if (scores[id] > scores[bestId]) {
          bestId = id;
        }
      }
      return (bestId, photoHash);
    } finally {
      interpreter.close();
    }
  } finally {
    options.delete();
  }
}

Float32List _preparePhoto(Uint8List bytes) {
  final decoded = img.decodeImage(bytes);
  if (decoded == null) {
    throw const FormatException('Không đọc được ảnh.');
  }

  final photo = img
      .bakeOrientation(decoded)
      .convert(format: img.Format.uint8, numChannels: 3);

  // PyTorch uses Pillow bilinear resizing on RGB photos with antialiasing.
  const size = 224;
  final pixels = photo.getBytes(order: img.ChannelOrder.rgb);
  final horizontal = _resizeRgbAxis(
    pixels,
    photo.width,
    photo.height,
    size,
    horizontal: true,
  );
  final resized = _resizeRgbAxis(
    horizontal,
    size,
    photo.height,
    size,
    horizontal: false,
  );

  final input = Float32List(resized.length);
  for (var i = 0; i < resized.length; i++) {
    input[i] = resized[i] / 127.5 - 1.0;
  }
  return input;
}

Uint8List _resizeRgbAxis(
    Uint8List rgb,
    int width,
    int height,
    int size, {
      required bool horizontal,
    }) {
  final sourceSize = horizontal ? width : height;
  if (sourceSize == size) return rgb;

  final scale = sourceSize / size;
  final radius = math.max(1.0, scale);
  final stride = horizontal ? 3 : width * 3;
  final outWidth = horizontal ? size : width;
  final outHeight = horizontal ? height : size;
  final result = Uint8List(outWidth * outHeight * 3);

  for (var coordinate = 0; coordinate < size; coordinate++) {
    final center = (coordinate + 0.5) * scale;
    final first = math.max(0, (center - radius + 0.5).toInt());
    final end = math.min(sourceSize, (center + radius + 0.5).toInt());
    final weights = [
      for (var i = first; i < end; i++)
        math.max(0.0, 1 - ((i + 0.5 - center) / radius).abs()),
    ];
    final weightSum = weights.fold<double>(
      0.0,
          (total, weight) => total + weight,
    );
    final lines = horizontal ? height : width;
    for (var line = 0; line < lines; line++) {
      final sourceStart = horizontal
          ? (line * width + first) * 3
          : (first * width + line) * 3;
      final targetStart = horizontal
          ? (line * outWidth + coordinate) * 3
          : (coordinate * outWidth + line) * 3;
      var red = 0.0;
      var green = 0.0;
      var blue = 0.0;
      for (var i = 0; i < weights.length; i++) {
        final index = sourceStart + i * stride;
        final weight = weights[i];
        red += rgb[index] * weight;
        green += rgb[index + 1] * weight;
        blue += rgb[index + 2] * weight;
      }
      result[targetStart] = (red / weightSum).round();
      result[targetStart + 1] = (green / weightSum).round();
      result[targetStart + 2] = (blue / weightSum).round();
    }
  }
  return result;
}