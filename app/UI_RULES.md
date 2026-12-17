# UI Rules — Smart Lock Owner App (`app/`)

Quy ước giao diện cho ứng dụng Flutter quản lý khóa thông minh offline (`app/`). Áp dụng cho theme chung và toàn bộ màn hình trong `app/lib/screens/`.

## 1. Hệ thống thiết kế & Theme

- **Material 3**: Bắt buộc dùng Material 3 (`useMaterial3: true`) qua `package:material_ui/material_ui.dart`.
- **ColorScheme.fromSeed**: Toàn bộ bảng màu được sinh từ một `seedColor` duy nhất (`Color(0xFF00796B)`):
  - Light theme: `ColorScheme.fromSeed(seedColor: _seedColor, brightness: Brightness.light)`
  - Dark theme: `ColorScheme.fromSeed(seedColor: _seedColor, brightness: Brightness.dark)`
- **Dark Mode**: Ứng dụng khai báo đầy đủ `theme`, `darkTheme` và `themeMode: ThemeMode.system`.
- **Không dùng màu cứng trong màn hình**: Không viết `Colors.white`, `Colors.black`, hay `Color(0xFF...)` trong `app/lib/screens/`. Mọi màu nền, chữ, viền, icon, thẻ đều lấy từ `Theme.of(context).colorScheme`:
  - Nền thẻ thường: `surfaceContainerLow` + viền `1px` màu `outlineVariant` (`elevation: 0`).
  - Nền nổi bật / trạng thái thành công / đã xác minh: `primaryContainer` + chữ `onPrimaryContainer` + icon `primary`.
  - Nền trạng thái chưa kích hoạt: `surfaceContainerHigh` + chữ/icon `onSurfaceVariant`.
  - Nền cảnh báo / lỗi / bản ghi sai chuỗi hash: `errorContainer` + chữ `onErrorContainer` + icon `error`.
  - Chữ chính / phụ: `onSurface` / `onSurfaceVariant`.

## 2. Lưới khoảng cách (Bội số của 8)

Mọi giá trị `padding`, `margin`, `SizedBox`, `Wrap.spacing`, `Wrap.runSpacing` phải là bội số của **8** (`0`, `8`, `16`, `24`, `32`):

| Token | Giá trị (`dp`) | Mục đích |
| :--- | :---: | :--- |
| `xs` | `8` | Khoảng cách chặt trong cùng nhóm (icon – nhãn, nhãn – điều khiển, giữa các chip) |
| `md` | `16` | Padding màn hình, padding thẻ tiêu chuẩn, khoảng cách giữa các thành phần |
| `lg` | `24` | Khoảng cách giữa các khối nội dung lớn, padding thẻ nổi bật (hero card) |
| `xl` | `32` | Tách vùng lớn khi cần |

Không sử dụng giá trị lẻ ngoài hệ 8 (như `6`, `10`, `12`, `20`). Kích thước vùng chạm tối thiểu cho nút bấm là `48×48`.

## 3. Bo góc (Border Radius 16)

- Bo góc thống nhất là **`16`** (`BorderRadius.circular(16)`) cho:
  - `Card`, thẻ hiển thị PIN (hero card), banner xác minh nhật ký, thẻ trạng thái rỗng/lỗi.
  - `FilledButton`, `OutlinedButton`, `IconButton` dạng tonal, `ChoiceChip`.
  - Ô nhập / `DropdownButtonFormField` (`OutlineInputBorder`), `ListTile` có khung/bấm được.
  - Thanh phân trang và `SnackBar`.
- Bật `clipBehavior: Clip.antiAlias` cho các `Card` chứa danh sách để nội dung con (như màu nền bản ghi lỗi) không tràn khỏi góc bo.

## 4. Typography & Định dạng hiển thị

- Sử dụng hệ chữ từ `Theme.of(context).textTheme` (`headlineSmall`, `titleMedium`, `titleSmall`, `bodyLarge`, `bodyMedium`, `bodySmall`, `labelLarge`).
- **Mã PIN 9 chữ số**: Nhóm `3-3-3`, bật `FontFeature.tabularFigures()` để các chữ số đều cột, đặt trong `FittedBox` để không vỡ dòng trên màn nhỏ.
- **Múi giờ hiển thị**: Mọi mốc thời gian hiển thị trên UI phải chuyển từ UTC sang **múi giờ máy (`.toLocal()`)** theo định dạng thống nhất `dd/MM/yyyy HH:mm (GMT±X)`. Dữ liệu mật mã và chuỗi log bên dưới vẫn giữ nguyên UTC theo `SPEC.md`.

## 5. Bố cục & Trợ năng

- Giới hạn bề rộng nội dung tối đa `560dp` (`ConstrainedBox`) và bọc trong `SafeArea`.
- Giữ đầy đủ `tooltip`, `semanticLabel` và `Semantics(liveRegion: true)` cho banner trạng thái xác minh nhật ký.
- Không thay đổi khóa test (`ValueKey`), nhãn thao tác và hành vi logic khi chỉnh sửa giao diện.
