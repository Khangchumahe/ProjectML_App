# VNFood

VNFood là ứng dụng Android nhận diện 32 món ăn Việt từ ảnh chụp hoặc ảnh trong thư viện. Ứng dụng chạy mô hình ResNet-18 ngay trên điện thoại và có thể nhận diện, hiển thị công thức khi ngoại tuyến.

## Cài đặt trên Android

1. Nhận file `VNFood.apk` từ nhóm dự án và chép vào điện thoại.
2. Mở file trong ứng dụng quản lý tệp rồi chọn **Cài đặt**.
3. Mở **VNFood** và cho phép truy cập camera khi Android hỏi.

## Nhận diện món ăn

1. Đặt một món ăn ở giữa khung hình và bấm nút **Chụp ảnh**. Nếu đã có ảnh, bấm **Thư viện** ở bên trái rồi chọn ảnh.
2. Xem tên món ứng dụng dự đoán. Ảnh đủ sáng, rõ nét và tập trung vào một món giúp kết quả dễ kiểm tra hơn.
3. Bấm **Công thức** ở bên phải để xem nguyên liệu, định lượng và các bước làm. Bấm **Chụp lại** ở giữa để trở về camera.

Ứng dụng có thể nhầm các món trông giống nhau hoặc dự đoán một nhãn trong danh sách khi ảnh chứa món ngoài 32 nhãn hỗ trợ.

## Xem lịch sử

Bấm biểu tượng **Lịch sử** ở góc trên bên phải. Chọn một lượt để xem tên món, thời gian nhận diện và mở lại công thức. Ứng dụng lưu tối đa 20 lượt gần nhất trên điện thoại. Mỗi lượt chỉ lưu mã món và thời gian.

## Tự xuất APK từ mã nguồn

Mở terminal tại thư mục chứa `pubspec.yaml` trên máy đã cài Flutter và Android SDK, rồi chạy:

```sh
flutter pub get
flutter build apk --release
```

File tạo ra tại `build/app/outputs/flutter-apk/app-release.apk`. Có thể đổi tên file thành `VNFood.apk` trước khi chia sẻ.
