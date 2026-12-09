# MomCare+

MomCare+ là ứng dụng Flutter cho người dùng Việt Nam theo dõi thai kỳ và chuẩn bị mang thai. App gồm:
- tuần thai, thai giáo và mẹo hằng ngày
- nhật ký sức khỏe
- lịch khám và tiêm phòng
- chu kỳ và ngày dễ thụ thai
- nhật ký ảnh bụng bầu
- bộ đếm cử động thai và cơn co

Ứng dụng chạy offline: mọi dữ liệu nằm trên máy, được mã hóa, không có tài khoản, server, analytics hay quảng cáo. Nội dung sức khỏe chỉ để tham khảo và vẫn đang chờ bác sĩ duyệt.

## 1. Yêu cầu môi trường

| Công cụ | Phiên bản đã dùng | Ghi chú |
|---|---|---|
| Flutter | 3.41.6 (stable), Dart 3.11.4 | `pubspec.yaml` yêu cầu Dart `^3.8.1` |
| Android SDK | target API 36, minSdk 26 | Cài qua Android Studio |
| JDK | 17 trở lên (đã dùng JDK 21 đi kèm Android Studio) | Gradle 8.12, Kotlin/Java target 11 |
| Node.js | 18 trở lên (đã dùng 24) | Chỉ cần khi sửa nội dung trong `content_source/` |
| Xcode, CocoaPods | Bản mới nhất trên macOS | Chỉ cần cho iOS, iOS 16.0 trở lên |

Kiểm tra môi trường:

```bash
flutter doctor -v
```

## 2. Chạy source lần đầu

```bash
git clone https://github.com/ntlong25/momcare.git
cd momcare
flutter pub get
flutter run
```

- **Android:** chạy được trên máy thật hoặc emulator, nên dùng Pixel API 34 trở lên.
- **iOS:** phải chạy `pod install` trong thư mục `ios/` trước. Bản iOS chưa được build và kiểm thử.
- **Lần mở đầu:** app hiện tuyên bố miễn trừ y tế (phải kéo xuống cuối mới bấm được "Đồng ý"), rồi tới onboarding và chọn chế độ: chuẩn bị mang thai hoặc đang mang thai.

Mã sinh tự động (adapter Hive `*.g.dart` và file ngôn ngữ trong `lib/l10n/`) đã có sẵn trong repo, nên không cần chạy thêm gì để build.

## 3. Cấu trúc thư mục

```
lib/
  core/          theme, model, service, provider, widget dùng chung, hằng số
  features/      mỗi màn hình hoặc tính năng một thư mục (home, tracking, fertility, ...)
  l10n/          chuỗi ngôn ngữ (app_vi.arb, app_en.arb) và mã sinh
assets/
  content/       nội dung JSON: tuần thai, cẩm nang, thai giáo, mẹo, thực phẩm, nguồn
  fonts/         Be Vietnam Pro (SIL OFL 1.1)
  branding/      file gốc của icon app (SVG, PNG)
content_source/  script sinh nội dung, ghi chú cho bác sĩ, hồ sơ duyệt (review/)
android/, ios/   dự án native: widget Android, nhắc lịch, camera, icon
test/            unit test và widget test
```

Tài liệu khác:

| File | Nội dung |
|---|---|
| `PLAN.md` | Nhật ký các phase, lỗi đã biết, kết quả kiểm thử |
| `CONTENT_SCHEMA.md` | Định dạng JSON của nội dung |
| `AGENTS.md` | Quy tắc cho agent |
| `RELEASE_QA_CHECKLIST.md` | Checklist kiểm thử trước khi phát hành |
| `STORE_METADATA_CHECKLIST.md` | Checklist thông tin trên store |

## 4. Lệnh phát triển thường dùng

```bash
flutter analyze                 # 0 lỗi, 0 cảnh báo (còn 16 info cũ)
flutter test                    # toàn bộ test
dart format lib test            # định dạng code
```

Khi sửa model Hive (`lib/core/models/`, các class có `@HiveType`), cần sinh lại adapter:

```bash
dart run build_runner build --delete-conflicting-outputs
```

- **Model viết adapter tay:** `fertility_log_model.dart` (typeId 6) có adapter tự viết. Khi thêm model mới, typeId không được trùng.
- **Chuỗi ngôn ngữ:** sửa trong `lib/l10n/*.arb`. `flutter pub get` hoặc `flutter run` sẽ tự sinh lại mã vì `generate: true` đã bật.
- **Icon app:** sau khi sửa ảnh trong `assets/branding/`, chạy:

```bash
dart run flutter_launcher_icons
```

Generator này sẽ sửa dòng `ASSETCATALOG_COMPILER_GENERATE_SWIFT_ASSET_SYMBOL_EXTENSIONS` trong `ios/Runner.xcodeproj/project.pbxproj`. Hãy đặt lại thành `YES` trước khi commit.

### Quy ước giao diện
- **Màu:** lấy từ theme (`lib/core/theme/app_theme.dart`, `app_tokens.dart`). Không viết cứng `Colors.*` hay `Color(0x...)`; test `no_hardcoded_colors_test.dart` sẽ báo lỗi.
- **Màu đào và bạc hà:** chỉ dùng cho thẻ thai giáo và thẻ mẹo.
- **Màu đỏ cấp cứu:** dùng token `emergency` cho nút 115 và thẻ khẩn cấp.
- **Animation:** dùng `AppMotion`, và tắt khi máy bật giảm chuyển động.

## 5. Nội dung y khoa

Không sửa JSON trong `assets/content/` bằng tay. Hãy sửa file sinh trong `content_source/build/`, rồi chạy:

```bash
node content_source/build/build_all.js                 # sinh lại assets/content/*
dart run content_source/validate.dart                  # kiểm tra định dạng
node content_source/build/export_review.js             # xuất hồ sơ cho bác sĩ duyệt
```

- **Trạng thái duyệt:** mọi nội dung đang có `reviewStatus: draft_requires_medical_review`, nên app hiện ghi chú "đang chờ bác sĩ duyệt". Chỉ đổi thành `approved` khi đã có bác sĩ duyệt.
- **Hồ sơ duyệt:** nằm ở `content_source/review/` (file CSV mở bằng Excel). Điểm cần bác sĩ ưu tiên xem nằm trong `content_source/CONTENT_NOTES.md`.
- **Ảnh tuần thai:** khi có ảnh, đặt vào `assets/images/weeks/week_XX.webp`. Khi chưa có, app hiện hình thay thế. Prompt tạo ảnh nằm trong `content_source/image_prompts.md`.

## 6. Cấu hình

### Link chính sách
Sửa trong `lib/core/constants/app_constants.dart`:

```dart
static const String privacyPolicyUrl = 'https://.../privacy-policy';
static const String medicalDisclaimerUrl = 'https://.../medical-disclaimer';
```

Khi link còn là `example.com`, nút "Mở trên website" bị ẩn và app chỉ hiện nội dung trong app. Google Play bắt buộc phải có link chính sách thật.

Hằng số `disclaimerVersion` trong cùng file dùng để hỏi lại người dùng: tăng nó lên khi nội dung miễn trừ thay đổi, app sẽ hiện lại màn đồng ý.

### Mã hóa dữ liệu
Dữ liệu Hive được mã hóa AES. Khóa tự tạo lần đầu và lưu trong Keystore (Android) hoặc Keychain (iOS) qua `flutter_secure_storage`, không cần cấu hình. Android đặt `allowBackup="false"`, nên dữ liệu không được sao lưu lên Google và không tự chuyển sang máy mới.

### Quyền và tính năng native (Android)

| Tính năng | Cấu hình |
|---|---|
| Thông báo và nhắc lịch | `POST_NOTIFICATIONS`, `RECEIVE_BOOT_COMPLETED`; báo thức không chính xác, không cần quyền báo thức chính xác |
| Camera trong app | `CAMERA` (camera không bắt buộc), xin quyền khi chụp lần đầu |
| Health Connect | Đọc `READ_MENSTRUATION`. Android 14 trở lên có sẵn; máy cũ hơn cần cài app Health Connect |
| Widget màn hình chính | `QuickCameraWidget`, `CycleWidgetLarge`, `CycleWidgetSmall` khai báo trong `AndroidManifest.xml` |

App iOS chưa có widget, và quyền Apple Health trên iOS chưa được kiểm thử.

### Định danh app
- **Android:** `com.ntlong25.momcare`, trong `android/app/build.gradle.kts`.
- **Phiên bản:** dòng `version:` trong `pubspec.yaml`, dạng `1.0.0+1` với `versionName+versionCode`. Mỗi lần nộp store phải tăng số sau dấu `+`. Hằng `appVersion` trong `lib/core/constants/app_constants.dart` cũng phải đổi theo `versionName`.

## 7. Build bản phát hành

### Android

**Bước 1. Tạo khóa upload.** Chỉ làm một lần, và giữ file khóa cùng mật khẩu ở nơi an toàn: mất khóa là không cập nhật được app.

```bash
keytool -genkey -v -keystore ~/momcare-upload.jks -keyalg RSA -keysize 2048 -validity 10000 -alias upload
```

**Bước 2. Tạo `android/key.properties`.** Không commit file này. `android/.gitignore` đã chặn sẵn `key.properties` và `*.jks`.

```properties
storePassword=...
keyPassword=...
keyAlias=upload
storeFile=C:/duong-dan/momcare-upload.jks
```

**Bước 3. Cấu hình ký app.** Hiện `android/app/build.gradle.kts` đang ký bản release bằng khóa debug. Google Play từ chối các bản như vậy, nên cần thay bằng đoạn sau:

```kotlin
import java.util.Properties
import java.io.FileInputStream

val keystoreProperties = Properties().apply {
    val file = rootProject.file("key.properties")
    if (file.exists()) load(FileInputStream(file))
}

android {
    signingConfigs {
        create("release") {
            keyAlias = keystoreProperties["keyAlias"] as String?
            keyPassword = keystoreProperties["keyPassword"] as String?
            storeFile = (keystoreProperties["storeFile"] as String?)?.let { file(it) }
            storePassword = keystoreProperties["storePassword"] as String?
        }
    }
    buildTypes {
        release {
            signingConfig = signingConfigs.getByName("release")
        }
    }
}
```

**Bước 4. Build:**

```bash
flutter build appbundle --release     # file nộp Google Play: build/app/outputs/bundle/release/app-release.aab
flutter build apk --release           # file APK để cài thử
```

### iOS (cần macOS)

```bash
cd ios && pod install && cd ..
open ios/Runner.xcworkspace           # chọn Team ở Signing & Capabilities, bật HealthKit
flutter build ipa --release
```

Bản iOS chưa từng được build. Lần đầu nên kiểm tra kỹ quyền camera, ảnh và Apple Health trong `ios/Runner/Info.plist`.

### Trước khi nộp store
1. **Link chính sách:** thay link `example.com` bằng link thật, và thêm email hỗ trợ.
2. **Nội dung y khoa:** bác sĩ duyệt xong, ít nhất là các bài dấu hiệu nguy hiểm, lịch khám và phần canh ngày thụ thai.
3. **Checklist:** làm theo `RELEASE_QA_CHECKLIST.md` và `STORE_METADATA_CHECKLIST.md`. Nhớ khai báo thêm camera, ảnh, nhật ký que thử/ngày gần gũi, thông báo và widget.
4. **Kiểm thử thật:** chạy thử bản release trên điện thoại thật.

## 8. Xử lý sự cố

| Hiện tượng | Cách xử lý |
|---|---|
| Emulator tự tắt vì lỗi driver đồ họa | Mở bằng đồ họa phần mềm: `emulator -avd <tên> -gpu swiftshader_indirect` |
| `INSUFFICIENT_STORAGE` khi cài lên emulator | Build cho một kiến trúc: `flutter build apk --debug --target-platform android-x64` |
| Log báo `EncryptedSharedPreferences initialization failed` khi mở app | Đã biết trên emulator: thư viện tự chuyển cách mã hóa dự phòng và dữ liệu vẫn mở được. Cần kiểm tra lại trên máy thật |
| Lỗi biên dịch gói `image` (`decodeLazy`) | Giữ ràng buộc `image: ">=4.0.0 <4.11.0"` trong `pubspec.yaml`, vì `pdf` 3.12 chưa tương thích bản mới hơn |
| Widget hiện ô xám sau khi buộc dừng app | Đây là hành vi của Android: lần bấm đầu chỉ khôi phục widget, bấm lần nữa là chạy |
