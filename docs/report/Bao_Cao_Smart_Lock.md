# BÁO CÁO ĐỒ ÁN MÔN HỌC HỆ THỐNG NHÚNG

**ĐẠI HỌC BÁCH KHOA HÀ NỘI**  
**Đề tài:** Thiết kế và Chế tạo Khóa Cửa Thông Minh Ngoại Tuyến cho Mô hình Lưu trú Ngắn hạn (*Offline Smart Lock for Short-Term Rentals — Smart_Lock*)

- **Học phần:** Hệ thống Nhúng (*Embedded Systems*)
- **Nhóm thực hiện:** [Điền họ tên & MSSV 4 thành viên — TV1, TV2, TV3, TV4]
- **Giảng viên hướng dẫn:** [Điền họ tên Giảng viên hướng dẫn]
- **Nền tảng mục tiêu:** `ESP32-WROOM-32` (`ESP-IDF v5.x` C + `NimBLE` + `mbedTLS`) | `Flutter (Dart)` Owner App | `Python 3.11+` Reference & Attack Test Suite
- **Năm thực hiện:** 2026

---

## BẢN ĐỒ KHUNG BÁO CÁO & VAI TRÒ TỪNG CHƯƠNG

> **Mục đích của bảng này:** Giúp người đọc, giảng viên và các thành viên trong nhóm nhìn rõ **trục lập luận xuyên suốt** của toàn bộ báo cáo 7 chương. Mỗi chương đảm nhận một vai trò độc lập trong chuỗi thiết kế kỹ thuật (từ *Đặt vấn đề* → *Cơ sở & Yêu cầu* → *Phần cứng* → *Phần mềm* → *Bảo mật* → *Kiểm chứng* → *Đánh giá*), không chồng chéo và luôn tạo đầu vào rõ ràng cho chương kế tiếp.

| Chương | Tên chương | Vai trò cốt lõi trong báo cáo | Câu hỏi kỹ thuật chương này trả lời | Đầu ra bàn giao cho chương sau | Thành viên phụ trách chính |
| :--- | :--- | :--- | :--- | :--- | :--- |
| **Chương 1** | **Giới thiệu đề tài** | **Định khung bài toán & cam kết mục tiêu** | *Làm sản phẩm gì, cho ai, giải quyết nỗi đau nào và giới hạn phạm vi ở đâu?* | Mục tiêu thiết kế & phạm vi triển khai | Cả nhóm |
| **Chương 2** | **Khảo sát hiện trạng, nghiên cứu liên quan & Phân tích yêu cầu** | **Chứng minh tính cần thiết & chốt chỉ tiêu đầu vào (SLA)** | *Vì sao các khóa hiện có chưa phù hợp? Giải pháp đề xuất hơn ở điểm nào và phải đạt những thông số cụ thể nào (`FR`/`NFR`)?* | Tập yêu cầu định lượng (`FR`, `NFR-01`–`NFR-06`) làm chuẩn thiết kế & nghiệm thu | Cả nhóm |
| **Chương 3** | **Kiến trúc hệ thống & Thiết kế phần cứng** | **Xây dựng nền tảng vật lý, năng lượng và ranh giới tin cậy** | *Hệ thống gồm những khối nào, đi dây/cấp nguồn ra sao để không sụt áp reset MCU, tiết kiệm pin và bảo vệ phần cứng khỏi can thiệp vật lý?* | Ranh giới tin cậy (*Trust Boundary*), mạch nguồn cách ly 6V/3.3V, bảng chân GPIO chốt cứng | Thành viên 1 & Thành viên 3 |
| **Chương 4** | **Thiết kế phần mềm nhúng (Firmware) & Ứng dụng di động** | **Tổ chức phần mềm có cấu trúc, dễ kiểm thử & vận hành tất định** | *Firmware tổ chức phân lớp ra sao? HAL giao tiếp phần cứng thế nào? Máy trạng thái FSM điều phối các tình huống thực tế và App chủ nhà vận hành ra sao?* | Kiến trúc 4 lớp (`sl_hal`, `sl_storage`, `sl_sec`, `lock_fsm`), 7 trạng thái FSM, bố cục NVS & luồng Flutter App | Thành viên 1, 2 & 3 |
| **Chương 5** | **Thiết kế An toàn & Bảo mật** | **Trình bày giá trị cốt lõi và chiều sâu học thuật của đề tài** | *Làm sao sinh mã theo giờ mà không cần Internet? Làm sao chống nghe lén/phát lại BLE, chống dò mã, chống tháo pin đồng hồ và chống sửa nhật ký?* | Hệ khóa HKDF, thuật toán Feistel 30-bit, giao thức BLE 2 lớp, phòng thủ Brute-Force / `RTC_TAMPER` / Hash-Chain | Thành viên 4 (phối hợp TV2, TV3) |
| **Chương 6** | **Triển khai, Kiểm thử & Đánh giá kết quả** | **Cung cấp bằng chứng thực nghiệm chứng minh hệ thống đạt yêu cầu** | *Mã nguồn có đạt chuẩn an toàn không? C/Dart/Python có khớp 100% không? Hệ thống có đứng vững trước 4 kịch bản tấn công và chạy thực tế trên board không?* | Báo cáo MISRA-C, kết quả Test Vectors, kết quả 4 kịch bản tấn công, kịch bản Demo & bảng đối chiếu SLA | Thành viên 4 & Cả nhóm |
| **Chương 7** | **Kết luận & Hướng phát triển** | **Tổng kết khách quan & định hướng nâng cấp sản phẩm** | *Đề tài đã đạt được gì so với Chương 1–2, còn hạn chế kỹ thuật nào và cần làm gì để thương mại hóa?* | Tổng kết giá trị đề tài & lộ trình phát triển | Cả nhóm |

---

## DANH MỤC TỪ VIẾT TẮT

| Viết tắt | Tiếng Anh | Giải thích tiếng Việt |
| :--- | :--- | :--- |
| **ADC** | Analog-to-Digital Converter | Bộ chuyển đổi tín hiệu tương tự sang số |
| **AES-CBC** | Advanced Encryption Standard — Cipher Block Chaining | Chuẩn mã hóa đối xứng AES chế độ móc nối khối |
| **BLE** | Bluetooth Low Energy | Công nghệ kết nối Bluetooth năng lượng thấp |
| **ENC_MITM** | Encrypted with Man-in-the-Middle Protection | Yêu cầu mã hóa liên kết kèm chống tấn công xen giữa |
| **EtM** | Encrypt-then-MAC | Mô hình mã hóa trước rồi mới tính mã xác thực thông điệp |
| **FAR** | False Acceptance Rate | Tỉ lệ chấp nhận sai (đoán trúng ngẫu nhiên) |
| **FSM** | Finite State Machine | Máy trạng thái hữu hạn |
| **GATT** | Generic Attribute Profile | Hồ sơ thuộc tính chung của BLE |
| **HAL** | Hardware Abstraction Layer | Lớp trừu tượng hóa phần cứng |
| **HIL** | Hardware-in-the-Loop | Kiểm thử tích hợp trực tiếp với phần cứng thực |
| **HKDF** | HMAC-based Key Derivation Function | Hàm dẫn xuất khóa dựa trên HMAC (RFC 5869) |
| **HMAC** | Hash-based Message Authentication Code | Mã xác thực thông điệp dựa trên hàm băm |
| **LE SC** | Low Energy Secure Connections | Kết nối bảo mật năng lượng thấp (BLE 4.2+) |
| **MISRA-C** | Motor Industry Software Reliability Association — C | Bộ quy chuẩn lập trình C an toàn cho hệ thống nhúng |
| **NVS** | Non-Volatile Storage | Bộ nhớ lưu trữ bền vững trên Flash của ESP32 |
| **OSF** | Oscillator Stop Flag | Cờ báo dừng bộ dao động trên IC thời gian thực DS3231 |
| **PBKDF2** | Password-Based Key Derivation Function 2 | Hàm dẫn xuất khóa từ mật khẩu có lặp và muối (salt) |
| **RTC** | Real-Time Clock | Đồng hồ thời gian thực |
| **SLA** | Service Level Agreement | Cam kết mức chỉ tiêu hiệu năng/chất lượng hệ thống |
| **TRNG** | True Random Number Generator | Bộ sinh số ngẫu nhiên thật phần cứng |

---

# CHƯƠNG 1: GIỚI THIỆU ĐỀ TÀI

> **[VAI TRÒ CỦA CHƯƠNG 1]**  
> Chương 1 có nhiệm vụ **định khung bài toán thực tế, xác lập mục tiêu và giới hạn phạm vi** của đồ án. Chương này giúp người đọc hiểu rõ *tại sao* đề tài chọn hướng **khóa thông minh ngoại tuyến (Offline-First)** thay vì khóa IoT kết nối Wi-Fi thông thường, đồng thời làm rõ cơ cấu phân công nhiệm vụ trong nhóm.

## 1.1 Đặt vấn đề

Trong những năm gần đây, mô hình kinh doanh lưu trú ngắn hạn như homestay, căn hộ dịch vụ (*serviced apartment*) và phòng cho thuê tự nhận phòng (*self check-in*) phát triển mạnh mẽ. Tuy nhiên, khâu quản lý ra vào tại cửa phòng vẫn tồn tại ba vấn đề cốt lõi:

1. **Chi phí vận hành bàn giao chìa khóa thủ công cao:** Chủ nhà phải trực tiếp gặp khách giao/thu chìa khi khách nhận phòng muộn hoặc trả phòng sớm, gây lãng phí thời gian và nhân lực.
2. **Rủi ro an ninh với chìa cơ và mật khẩu tĩnh:** Chìa khóa cơ dễ bị thất lạc hoặc sao chép trái phép; các khóa mã số thông thường dùng mật khẩu cố định đòi hỏi chủ nhà phải đến tận cửa để đổi mã sau mỗi lượt khách.
3. **Hạn chế về hạ tầng mạng tại cửa phòng:** Nhiều khóa thông minh trên thị trường phụ thuộc hoàn toàn vào Wi-Fi và máy chủ đám mây (Cloud). Khi mất điện lưới, đứt cáp quang, hoặc vùng hành lang bị yếu sóng Wi-Fi, khóa không thể cập nhật mật khẩu mới từ xa và tiêu hao pin rất nhanh do phải duy trì kết nối Wi-Fi liên tục.

Từ thực tiễn trên, bài toán đặt ra là xây dựng một hệ thống khóa cửa thông minh **hoạt động độc lập hoàn toàn ngoại tuyến (Offline-First)**: chủ nhà có thể cấp mã mở khóa có hiệu lực theo khung giờ từ bất kỳ đâu mà không cần khóa nối Internet, đồng thời quản trị cục bộ (đồng bộ giờ, thu hồi mã, kiểm tra nhật ký chống giả mạo) qua Bluetooth Low Energy (BLE) khi ở gần cửa.

## 1.2 Mục tiêu đề tài

Đề tài hướng đến thiết kế, hiện thực hóa và kiểm chứng một mẫu hệ thống khóa cửa thông minh ngoại tuyến (`Smart_Lock`) đáp ứng các mục tiêu cụ thể sau:

- **Thiết kế phần cứng ổn định và tiết kiệm năng lượng:** Xây dựng mạch điều khiển trên vi điều khiển `ESP32-WROOM-32` tích hợp bàn phím cảm ứng `TTP229`, đồng hồ thời gian thực `DS3231`, màn hình `OLED SSD1306`, cơ cấu chốt động cơ `GA12-N20 + TB6612FNG` kèm mạch nguồn cách ly và cắt nguồn bằng MOSFET (`0 mA` dòng giữ).
- **Thiết kế kiến trúc phần mềm nhúng phân lớp & bền vững:** Triển khai firmware bằng C thuần trên `ESP-IDF v5.x` chia thành 4 lớp rõ ràng (`sl_hal`, `sl_storage`, `sl_sec`, `lock_fsm`), đảm bảo máy trạng thái vận hành tất định, tự động khóa sau `5 giây` theo cảm biến cửa và có khả năng kiểm thử đơn vị độc lập trên máy chủ.
- **Triển khai bảo mật đa lớp mức cao:** Xây dựng hệ phân cấp khóa `HKDF-SHA256`, thuật toán sinh/giải mã mật khẩu ngoại tuyến **Feistel 30-bit (6 vòng + Cycle-Walking)** hỗ trợ 3 loại mã (*Duration*, *One-time*, *Permanent*), giao thức BLE lai 2 lớp (`LE SC + Passkey + Encrypt-then-MAC`), kết hợp phòng thủ chống Brute-Force, chống giả mạo đồng hồ `DS3231` và chuỗi băm `SHA-256` bảo vệ nhật ký.
- **Xây dựng ứng dụng chủ nhà và kiểm chuẩn chất lượng:** Phát triển ứng dụng di động trên **Flutter (Dart)** tương thích từng byte với firmware C thông qua bộ kiểm thử chuẩn hóa từ **Python Reference Engine**, đồng thời kiểm chuẩn mã nguồn lõi bảo mật theo **MISRA-C:2012**.

## 1.3 Phạm vi nghiên cứu và Phân công công việc

### Phạm vi triển khai
- **Phần cứng:** Hoàn thiện mạch nguyên lý, bảng đấu nối và mô hình thử nghiệm hoạt động đầy đủ trên `ESP32-WROOM-32` (chưa chế tạo vỏ kim loại đúc thương mại; chưa gắn công tắc hành trình cơ khí phát hiện kẹt chốt).
- **Firmware:** Triển khai đầy đủ 4 lớp trên `ESP-IDF v5.x` (`NimBLE`, `mbedTLS`, `NVS`, `driver/i2c_master.h`), hỗ trợ chế độ kiểm tra từng ngoại vi (`SL_SELFTEST_MODE`), chế độ demo ngoại tuyến (`SL_DEMO_MODE`) và chế độ ghép nối BLE thực tế.
- **Phần mềm đối ứng & Kiểm thử:** Ứng dụng chủ nhà Flutter, công cụ sinh mã/kiểm thử HIL bằng Python (`gen_pin.py`, `test_ble_hil.py`), và bộ kiểm thử tự động kiểm tra tương thích đa ngôn ngữ cùng 4 kịch bản tấn công.

### Phân công công việc trong nhóm (4 thành viên)

| Thành viên | Phân hệ phụ trách | Sản phẩm bàn giao chính |
| :--- | :--- | :--- |
| **Thành viên 1** | Phần cứng & Driver HAL (`sl_hal`) | Sơ đồ mạch nguồn cách ly 6V/3.3V, bảng chân GPIO ESP32, mô hình mạch thật, bộ driver C (`TTP229`, `OLED`, `DS3231`, `TB6612FNG/N20`, `Reed`, `ADC1`) và chế độ `hal_selftest`. |
| **Thành viên 2** | Ứng dụng Chủ nhà (`Flutter Owner App`) | Ứng dụng Flutter (`flutter_blue_plus`, `pointycastle`, `flutter_secure_storage`): ghép đôi BLE, sinh mã Offline Feistel Time-PIN, đồng bộ & xác minh chuỗi băm nhật ký, cảnh báo `RTC_TAMPER`. |
| **Thành viên 3** | Kiến trúc hệ thống, Core FSM & Lưu trữ NVS | Sơ đồ khối chức năng, kiến trúc 4 lớp, máy trạng thái `lock_fsm` (7 trạng thái), định thời Auto-Relock 5s, phân luồng PIN 6/9 số, cầu nối `app_ble_bridge` và quản lý quota NVS. |
| **Thành viên 4** | An toàn, Mật mã, Giao thức BLE & Kiểm thử (`sl_sec`) | Các module `sl_crypto`, `sl_offline_pin`, `sl_ble_proto`, `sl_ble_gatt`, `sl_storage_nvs`; tuân thủ MISRA-C:2012; Python Reference Engine sinh JSON Test Vectors & 4 kịch bản tấn công. |

---

# CHƯƠNG 2: KHẢO SÁT HIỆN TRẠNG, NGHIÊN CỨU LIÊN QUAN & PHÂN TÍCH YÊU CẦU

> **[VAI TRÒ CỦA CHƯƠNG 2]**  
> Chương 2 đóng vai trò **cơ sở khoa học và đặc tả đầu vào**. Thông qua khảo sát sản phẩm thương mại và các nghiên cứu học thuật liên quan, chương này chỉ ra điểm yếu của các kiến trúc khóa phổ biến để chứng minh tính hợp lý của giải pháp đề xuất, sau đó chuyển hóa toàn bộ mục tiêu thành **bộ yêu cầu chức năng (`FR`) và phi chức năng (`NFR`) định lượng** làm thước đo cho các chương thiết kế (Chương 3–5) và nghiệm thu (Chương 6).

## 2.1 Khảo sát sản phẩm thương mại tham chiếu (`igloohome`)

Sản phẩm tham chiếu tiêu biểu trong phân khúc khóa lưu trú ngắn hạn là dòng **igloohome Deadbolt 2S / Mortise 2**. Kiến trúc của dòng sản phẩm này nổi bật nhờ hai đặc điểm:
- **Cơ chế Offline AlgoPIN:** Khóa và ứng dụng di động chia sẻ một khóa bí mật chung tại thời điểm khởi tạo (Provisioning). Nhờ đó, ứng dụng chủ nhà có thể sinh mã mở khóa có hiệu lực theo khoảng thời gian (theo giờ, một lần hoặc vĩnh viễn) hoàn toàn ngoại tuyến mà không cần Wi-Fi hay Gateway trung gian.
- **Quản trị cục bộ qua BLE:** Các tác vụ nhạy cảm như đồng bộ thời gian, thu hồi mã trước hạn và kéo lịch sử ra vào được thực hiện qua kênh BLE tầm gần khi chủ nhà đứng cạnh khóa.

Đề tài kế thừa triết lý **Offline-First + BLE** của `igloohome`, đồng thời minh bạch hóa toàn bộ thiết kế mật mã (Feistel 30-bit công khai thuật toán, bảo vệ khóa theo RFC 5869) và bổ sung các cơ chế phòng thủ chủ động chống tấn công vật lý vào đồng hồ `DS3231` và chống sửa đổi nhật ký cục bộ bằng chuỗi băm `SHA-256`.

## 2.2 Tổng quan các nghiên cứu liên quan và Định vị giải pháp

Qua tổng hợp 17 tài liệu và công trình nghiên cứu về khóa cửa thông minh (thu thập trong thư mục tham khảo của dự án), các giải pháp hiện nay chia thành ba nhóm chính:

1. **Nhóm khóa IoT kết nối Wi-Fi / Cloud:** Sử dụng ESP8266/ESP32 kết nối thường trực lên máy chủ đám mây để xác thực mã mở cửa và ghi log từ xa. *Hạn chế:* tiêu thụ dòng lớn (khó vận hành lâu bằng pin), phụ thuộc hoàn toàn vào mạng Wi-Fi tại cửa và phát sinh bề mặt tấn công trên hạ tầng Cloud.
2. **Nhóm khóa sinh trắc học / Nhận diện khuôn mặt (AI, Deep Learning, mmWave trên Raspberry Pi):** Đạt độ tiện lợi cao nhưng yêu cầu bộ xử lý công suất lớn, tiêu hao năng lượng cao (thường phải cấp nguồn lưới), giá thành đắt và khó cấp quyền tạm thời từ xa cho khách thuê phòng ngắn hạn chưa từng đến nhận phòng.
3. **Nhóm khóa thẻ từ RFID:** Giá thành thấp và tiêu thụ điện ít, nhưng vẫn đòi hỏi trao thẻ vật lý cho khách, dễ bị sao chép thẻ tần số 125 kHz / MIFARE Classic và không tự hết hạn theo khung giờ đặt phòng.

### Bảng so sánh định vị giải pháp đề xuất

| Tiêu chí đánh giá | Khóa Wi-Fi / Cloud | Khóa AI / Raspberry Pi | Khóa RFID | **Smart_Lock (Đề xuất)** |
| :--- | :--- | :--- | :--- | :--- |
| **Phụ thuộc Internet tại cửa** | Rất cao (mất mạng mất cấp mã) | Trung bình – Cao | Không | **Không (Offline-First 100%)** |
| **Mức tiêu thụ năng lượng** | Cao (duy trì kết nối Wi-Fi) | Rất cao (cần nguồn lưới) | Thấp | **Rất thấp (Deep-sleep + cắt nguồn MOSFET 0 mA)** |
| **Cấp quyền từ xa theo giờ** | Có (qua Server) | Hạn chế (cần đăng ký khuôn mặt) | Không (cần thẻ vật lý) | **Có (Offline Feistel 30-bit Time-PIN)** |
| **Chi phí phần cứng** | Trung bình | Cao | Thấp | **Tối ưu (~linh kiện phổ thông ESP32)** |
| **Chống tấn công ngoại tuyến** | Phụ thuộc bảo mật Cloud | Trung bình | Thấp (dễ sao chép thẻ) | **Cao (BLE 2 lớp, Lockout, RTC Tamper, Hash-Chain Log)** |

## 2.3 Phân tích yêu cầu hệ thống

### 2.3.1 Yêu cầu chức năng (Functional Requirements — `FR`)

| Mã yêu cầu | Nhóm chức năng | Mô tả yêu cầu cụ thể |
| :--- | :--- | :--- |
| **FR-01** | Mở khóa ngoại tuyến | Hỗ trợ mở khóa bằng **Master PIN cố định 6 chữ số + `#`** và **Offline Time-PIN 9 chữ số + `#`** gồm 3 loại: *Duration* (`1..672 giờ`), *One-time* (dùng 1 lần), *Permanent* (vĩnh viễn). Không dùng mã nhiễu (Decoy PIN). |
| **FR-02** | Cơ cấu chấp hành & Nguồn | Đóng/mở chốt cửa tin cậy bằng động cơ có mạch cách ly nguồn và tự động ngắt hoàn toàn nguồn động lực sau mỗi chu kỳ vận hành (`0 mA` dòng giữ). |
| **FR-03** | Tự động khóa (Auto-Relock) | Tự động đẩy chốt khóa đúng **5 giây** sau khi cảm biến cửa (`Reed Switch`, lọc dội `50 ms`) xác nhận cửa đã đóng kín liên tục. Phát hiện và ghi nhận sự kiện cạy cửa (`DOOR_FORCED_OPEN`). |
| **FR-04** | Quản trị BLE chủ nhà | Chỉ cho phép duy nhất **1 thiết bị chủ nhà** (`Max Bonds = 1`) thực hiện ghép đôi (`Provisioning`), mở khóa (`CMD_UNLOCK`), đồng bộ giờ (`CMD_SYNC_TIME`), đổi Master PIN (`CMD_CHANGE_MASTER_PIN`), thu hồi PIN (`CMD_BLACKLIST_PIN`), kéo nhật ký (`CMD_GET_LOGS`) và hủy ghép đôi (`CMD_UNPAIR`). |
| **FR-11** | Chống phát lại & Sửa gói BLE | Mọi lệnh quản trị BLE phải được bảo vệ đồng thời bởi tầng liên kết (`LE SC + Passkey OLED + ENC_MITM`) và tầng ứng dụng (`Encrypt-then-MAC` + Nonce 16 byte dùng 1 lần). |
| **FR-12** | Chống dò mã Brute-Force | Nhập sai **5 lần liên tiếp** kích hoạt khóa bàn phím lũy tiến **`60 giây` → `300 giây`**, phát còi cảnh báo và ghi nhật ký. |
| **FR-13** | Nhật ký chống giả mạo | Lưu trữ 200 bản ghi Audit Log trong NVS theo cấu trúc chuỗi băm `SHA-256` (`20B/bản ghi`) kèm `anchor_chain_hash` chống đứt chuỗi khi quay vòng. |
| **FR-14** | Chống giả mạo thời gian RTC | Phát hiện bất thường đồng hồ `DS3231` (lỗi I2C, cờ `OSF == 1`, thời gian chạy lùi so với mốc `last_valid_utc`), chuyển trạng thái *Fail-Closed* chặn mã tạm thời và chỉ phục hồi qua `CMD_SYNC_TIME` có xác thực. |

### 2.3.2 Yêu cầu phi chức năng (Non-Functional Requirements — `NFR`)

| Mã yêu cầu | Chỉ tiêu | Ngưỡng mục tiêu chốt cứng (SLA) |
| :--- | :--- | :--- |
| **NFR-01** | Hiệu năng đáp ứng | Độ trễ mở khóa `< 1.0 giây` (từ khi nhấn `#` đến khi chốt kích hoạt); đồng bộ 50 bản ghi Audit Log qua BLE `< 5.0 giây` (phân trang `6 bản ghi/gói` tại `MTU >= 185B`). |
| **NFR-02** | Tiết kiệm năng lượng | Hỗ trợ chế độ Deep-sleep đánh thức qua bàn phím/nút Setup; dòng rò nhánh động cơ = `0 mA` khi đứng yên. |
| **NFR-03** | Hạn mức bộ nhớ NVS | Active Whitelist `W <= 199` mã (`16B/mã`), Used One-time `U <= 32` mã (`12B/mã`), Blacklist `B <= 32` mã (`12B/mã`), Audit Log vòng `200` bản ghi (`20B/mã`). |
| **NFR-04** | Tương thích đa ngôn ngữ | Khớp **100% từng byte** giữa C (ESP32), Dart (Flutter) và Python (Reference Engine) thông qua bộ `crypto_vectors_v1.json`. |
| **NFR-05** | Chất lượng mã nguồn | Lớp bảo mật lõi (`sl_sec`) tuân thủ nghiêm ngặt **MISRA-C:2012** (không cấp phát động, kiểm tra bằng `cppcheck --addon=misra` và ASan/UBSan). |
| **NFR-06** | Kiểm chứng bảo mật | Vượt qua toàn bộ **4 kịch bản tấn công** mô phỏng (BLE Replay/Bit-flip, Brute-Force, Audit Log Tampering, DS3231 RTC Tampering). |

---

# CHƯƠNG 3: KIẾN TRÚC HỆ THỐNG & THIẾT KẾ PHẦN CỨNG

> **[VAI TRÒ CỦA CHƯƠNG 3]**  
> Chương 3 hiện thực hóa các yêu cầu vật lý, năng lượng và độ tin cậy của Chương 2 thành **kiến trúc khối tổng thể và mạch điện tử cụ thể**. Vai trò trọng tâm của chương là chứng minh thiết kế phần cứng giải quyết triệt để các rủi ro thực tế trên ESP32: sụt áp gây Brownout Reset khi động cơ chạy, xung đột chân phần cứng (Flash/Strapping/ADC2), và ranh giới bảo vệ vật lý (*Trust Boundary*).

## 3.1 Sơ đồ khối chức năng tổng thể và Ranh giới tin cậy (*Trust Boundary*)

Hệ thống được phân tách thành hai vùng rõ rệt: **môi trường bên ngoài (không tin cậy)** gồm người dùng thao tác bàn phím, kênh truyền vô tuyến BLE, cổng cấp nguồn khẩn cấp USB-C 5V và chìa cơ dự phòng; và **vùng ranh giới tin cậy phần cứng (Trust Boundary)** nằm hoàn toàn ở mặt trong cánh cửa, bao bọc vi điều khiển ESP32, toàn bộ bộ nhớ NVS, mạch đồng hồ `DS3231`, dây tín hiệu cảm biến và hộp pin.

```mermaid
flowchart TB
    subgraph EXT["Môi trường bên ngoài (Ngoài vùng tin cậy)"]
        USER["Khách / Chủ nhà\n(Chạm PIN 6 số hoặc 9 số + #)"]
        APP["Flutter Owner App\n(BLE Client + Feistel Generator\n+ Hash-Chain Verifier)"]
        USB["Nguồn khẩn cấp USB-C 5V\n(Diode 1N5819)"]
        MECH["Chìa cơ dự phòng"]
    end

    subgraph PWR["Khối Nguồn Cách Ly 2 Nhánh"]
        BAT["Pin 6V (4x Pin 1.5V)\n+ Tụ hóa >= 1000 uF"]
        LDO["Ổn áp tuyến tính 3.3V\n(AMS1117-3.3 / HT7333)"]
        MOSFET["Mạch cắt nguồn High-Side\n(C1815 + P-MOSFET IRF9540N)"]
        ADC_DIV["Cầu phân áp 10k / 10k\n+ Tụ lọc 100 nF"]
    end

    subgraph TB["RANH GIỚI TIN CẬY PHẦN CỨNG (Mặt trong cửa — Trust Boundary)"]
        MCU["ESP32-WROOM-32\n(4 lớp: sl_hal / sl_storage / sl_sec / lock_fsm)"]
        KEYPAD["Bàn phím cảm ứng TTP229\n(16 phím — GPIO 25/26)"]
        RTC["RTC DS3231 (0x68)\n(I2C GPIO 21/22 + CR2032)"]
        OLED["OLED SSD1306 (0x3C)\n(Chung bus I2C GPIO 21/22)"]
        REED["Reed Switch MC-38 (GPIO 35)\n& Nút Setup (GPIO 36)"]
        IND["Còi 5V (GPIO 23)\nLED Xanh (16) / Đỏ (17)"]
        HBRIDGE["Cầu H TB6612FNG\n+ Động cơ GA12-N20 (6V)"]
    end

    USB --> BAT
    BAT --> LDO --> MCU
    BAT --> MOSFET --> HBRIDGE
    BAT --> ADC_DIV --> MCU
    USER --> KEYPAD --> MCU
    APP <-->|"BLE LE SC + EtM"| MCU
    MCU <--> RTC
    MCU --> OLED
    REED --> MCU
    MCU --> IND
    MCU -->|"GPIO 19"| MOSFET
    MCU -->|"GPIO 13,14,18,27"| HBRIDGE
    MECH -.-> HBRIDGE
```

> **[ĐỂ HÌNH ẢNH Ở ĐÂY: Hình 3.1 — Sơ đồ khối tổng thể hệ thống & Ranh giới tin cậy phần cứng (xuất hình sắc nét từ Mermaid trên hoặc vẽ lại bằng Draw.io)]**

### Các ràng buộc an ninh phần cứng bắt buộc
1. **Cách ly vật lý đường tín hiệu nhạy cảm:** Đường bus I2C nối tới `DS3231`, đường dây `TTP229`, `Reed Switch`, nút `Setup` và hộp pin đều đi phía mặt trong cửa, ngăn chặn kẻ tấn công từ bên ngoài chích tín hiệu hoặc tháo pin đồng hồ.
2. **Đóng cổng điều khiển qua UART:** Tuyệt đối không xây dựng bất kỳ lệnh mở khóa plaintext nào trên cổng `UART0` (`CP2102`); mọi quy trình xác minh PIN, kiểm tra Nonce và tính HMAC đều thực thi khép kín trong ESP32.

## 3.2 Thiết kế mạch nguồn cách ly 2 nhánh

Một vấn đề kinh điển trên các mạch khóa dùng ESP32 là hiện tượng **sụt áp gây Brownout Reset** khi động cơ khởi động kéo dòng đỉnh, kết hợp với hao pin nhanh do dòng rò của IC cầu H khi khóa đứng yên. Đề tài giải quyết bằng kiến trúc **nguồn cách ly 2 nhánh**:

1. **Nhánh động lực (`6V_MOTOR`):**
   - Nguồn chính từ bộ **4 pin đại 1.5V mắc nối tiếp (6V)**, mắc song song tụ hóa dung lượng lớn **`>= 1000 µF` (10V/16V)** sát đường nguồn động cơ để bù dòng khởi động tức thời.
   - Đóng/cắt nguồn hoàn toàn cho mạch cầu H bằng **mạch chuyển mạch cực dương (High-Side Switch)** gồm transistor NPN **C1815** (kích từ `GPIO 19` qua trở `4.7 kΩ`) điều khiển cực Gate của **P-MOSFET IRF9540N** (kéo lên `6V` bằng trở `10 kΩ`). Khi `GPIO 19 = LOW`, nguồn `VM` cấp cho `TB6612FNG` bị ngắt tuyệt đối, đưa dòng rò động lực về `0 mA`.
   - Hỗ trợ **cổng nguồn khẩn cấp USB-C 5V** bên ngoài, đi qua **Diode Schottky `1N5819`** (sụt áp thuận thấp) để cấp điện cứu hộ khi hết pin mà không gây dòng sạc ngược làm hỏng pin kiềm bên trong.
2. **Nhánh điều khiển (`3.3V_LOGIC`):**
   - Dùng bộ ổn áp tuyến tính `3.3V` (`AMS1117-3.3` hoặc `HT7333`) tách riêng nguồn nuôi cho `ESP32-WROOM-32`, màn hình `OLED SSD1306` và module thời gian thực `DS3231`.
   - Mạch giám sát điện áp pin sử dụng cầu phân áp **10 kΩ / 10 kΩ** kèm tụ gốm lọc nhiễu **100 nF** đưa vào kênh `ADC1_CH6` (`GPIO 34`) để đọc điện áp pin thực tế (đơn vị `mV`) mà không xung đột với bộ thu phát BLE.

## 3.3 Lựa chọn linh kiện và Sơ đồ ánh xạ chân ESP32-WROOM-32

### Lý do chọn cấu hình phần cứng chốt cứng
So với phương án phác thảo ban đầu (dùng ma trận phím cơ 4×4 và Servo MG996R), cấu hình mạch thực tế được tinh chỉnh sang **Bàn phím cảm ứng 16 phím `TTP229`** và **Động cơ giảm tốc `GA12-N20 (6V)` kết hợp cầu H `TB6612FNG`**:
- **`TTP229` (giao tiếp nối tiếp 2 dây `SCL/SDO`):** Giảm từ 8 chân GPIO xuống chỉ còn **2 chân** (`GPIO 25, 26`), tiết kiệm chân RTC GPIO quý giá của ESP32, tăng tính thẩm mỹ mặt ngoài khóa và hỗ trợ đánh thức Deep-sleep trực tiếp qua chân `SDO`.
- **`GA12-N20 + TB6612FNG + IRF9540N`:** Dễ lắp ghép cơ khí với thanh chốt trượt ngang hơn Servo góc quay giới hạn, dòng tiêu thụ nhỏ và ổn định hơn MG996R, đồng thời `TB6612FNG` có chân `STBY` kết hợp MOSFET `IRF9540N` giúp triệt tiêu hoàn toàn dòng tiêu thụ khi chốt đứng yên.

### Bảng ánh xạ chân GPIO chuẩn hóa trên `ESP32-WROOM-32`

*(Tuân thủ nghiêm ngặt quy tắc an toàn ESP32: tránh hoàn toàn chân Flash nội `GPIO 6–11`, UART0 nạp/debug `GPIO 1, 3`, các chân Strapping `GPIO 0, 2, 5, 12, 15`, và không sử dụng `ADC2` do xung đột với ngăn xếp BLE)*

| Khối chức năng | Linh kiện thực tế | Chân GPIO ESP32 | Yêu cầu điện tử & Đấu nối |
| :--- | :--- | :--- | :--- |
| **Bus I2C dùng chung** | `OLED SSD1306` (`0x3C`) & `DS3231 RTC` (`0x68`) | `GPIO 21` (SDA)<br>`GPIO 22` (SCL) | Dùng chung 1 bus I2C; gắn 2 điện trở kéo lên **`4.7 kΩ`** lên `3.3V_LOGIC`. |
| **Bàn phím cảm ứng** | `TTP229` (16 phím) | `GPIO 25` (SCL)<br>`GPIO 26` (SDO) | Hàn jumper `TP2` bật đủ 16 phím; `GPIO 26` là chân RTC GPIO đánh thức Deep-sleep (`EXT0`). |
| **Cắt nguồn động cơ** | `C1815` + `P-MOSFET IRF9540N` | `GPIO 19` | Trở cực B (`C1815`) và trở kéo lên `10 kΩ` tại cực G (`IRF9540N`) lên `6V_MOTOR` (`HIGH` = cấp nguồn, `LOW` = ngắt). |
| **Cầu H & Động cơ chốt** | `TB6612FNG` + `GA12-N20 (6V)` | `GPIO 13` (AIN1)<br>`GPIO 14` (AIN2)<br>`GPIO 18` (PWMA)<br>`GPIO 27` (STBY) | `VM` cấp sau `IRF9540N`, `VCC` cấp `3.3V`; kéo `STBY = LOW` và ngắt MOSFET sau hành trình chốt. |
| **Âm báo trạng thái** | Còi chip 5V + `C1815` | `GPIO 23` | Kích cực B `C1815` đóng/cắt nguồn 5V–6V cho còi tự kêu. |
| **Đèn báo trạng thái** | LED Xanh & LED Đỏ | `GPIO 16` (Xanh)<br>`GPIO 17` (Đỏ) | Mắc nối tiếp điện trở hạn dòng `220 Ω – 330 Ω` xuống GND. |
| **Đo điện áp pin** | Cầu phân áp (`ADC1_CH6`) | `GPIO 34` *(Input-only)* | Cầu phân áp `10 kΩ / 10 kΩ` + tụ lọc `100 nF` xuống GND. |
| **Cảm biến cửa** | `Reed Switch MC-38` | `GPIO 35` *(Input-only)* | Bắt buộc gắn trở kéo lên ngoài **`10 kΩ`** lên `3.3V` (`LOW` = cửa đóng). |
| **Nút nhấn cứng Setup** | Tactile Switch (mặt trong) | `GPIO 36 / VP` *(Input-only)* | Bắt buộc gắn trở kéo lên ngoài **`10 kΩ`** lên `3.3V` (`Active LOW`, giữ `>= 3s`). |

> **[ĐỂ HÌNH ẢNH Ở ĐÂY: Hình 3.2 — Sơ đồ nguyên lý chi tiết mạch điện tử (theo Sodocha.md) và Ảnh chụp thực tế mạch lắp ráp hoàn thiện trên mô hình]**

---

# CHƯƠNG 4: THIẾT KẾ PHẦN MỀM NHÚNG (FIRMWARE) & ỨNG DỤNG DI ĐỘNG

> **[VAI TRÒ CỦA CHƯƠNG 4]**  
> Nếu Chương 3 xây dựng "thể xác" phần cứng, thì Chương 4 xây dựng **"kiến trúc điều hành và luồng vận hành phần mềm"** ở cả hai phía (ESP32 Firmware và Flutter App). Trọng tâm của chương là chứng minh phần mềm được tách lớp khoa học (không viết dồn cục bộ trong `main.c`), có cơ chế đồng bộ đa tác vụ an toàn (Mutex I2C), quản lý trạng thái tất định không treo/lỗi logic, và dễ dàng kiểm thử độc lập từng thành phần.

## 4.1 Kiến trúc Firmware 4 lớp trên ESP-IDF v5.x

Toàn bộ firmware trong thư mục `firmware/` được viết bằng **C thuần trên nền tảng `ESP-IDF v5.x`**, phân tách nghiêm ngặt thành **4 lớp độc lập** (luồng gọi một chiều từ trên xuống, không phụ thuộc vòng tròn):

```mermaid
flowchart TB
    L4["Lớp 4: Ứng dụng & Máy trạng thái (firmware/main/)\nmain.c | lock_fsm.c | app_ble_bridge.c | hal_selftest.c"]
    L3["Lớp 3: Bảo mật, Mật mã & BLE (components/sl_sec/)\nsl_crypto.c | sl_offline_pin.c | sl_ble_proto.c | sl_ble_gatt.c"]
    L2["Lớp 2: Trừu tượng Lưu trữ (components/sl_sec/)\nsl_storage.h (Vtable) → sl_storage_nvs.c (ESP32) / sl_storage_mock.c (Host PC)"]
    L1["Lớp 1: Trừu tượng Phần cứng HAL (components/sl_hal/)\nhal_i2c.c | hal_oled.c | hal_rtc_ds3231.c | hal_keypad_ttp229.c | hal_lock_tb6612.c | hal_io.c | hal_sleep.c"]

    L4 --> L3
    L4 --> L2
    L4 --> L1
    L3 --> L2
```

> **[ĐỂ HÌNH ẢNH Ở ĐÂY: Hình 4.1 — Sơ đồ kiến trúc phân lớp 4 tầng của Firmware ESP32 và luồng tương tác giữa các module]**

### Lợi ích kỹ thuật của kiến trúc 4 lớp
- **Khả năng kiểm thử trên máy chủ (`Host Unit Testing`):** Nhờ lớp `sl_storage` sử dụng giao diện hàm (vtable `sl_storage_if_t`) và lớp `sl_sec` tách rời hoàn toàn khỏi driver GPIO/I2C, toàn bộ logic mật mã, Offline Time-PIN và giao thức BLE có thể biên dịch bằng `gcc` trên PC Linux để chạy kiểm thử Unity kèm ASan/UBSan mà không cần nạp liên tục lên chip.
- **Cô lập dữ liệu nhạy cảm:** Các khóa `Master_Seed`, `K_ENC`, `K_MAC`, `K_PIN` chỉ tồn tại bên trong phạm vi `sl_sec` và `sl_storage`; lớp giao diện `sl_hal` và vòng lặp `main` không truy cập trực tiếp khóa bí mật.

## 4.2 Lớp trừu tượng phần cứng (`sl_hal`)

Lớp `sl_hal` (`firmware/components/sl_hal/`) đóng gói toàn bộ driver ngoại vi sau một giao diện thống nhất duy nhất là `sl_hal.h`, với các thiết kế kỹ thuật trọng yếu:

- **Thống nhất 1 bus I2C mới (`driver/i2c_master.h`) có Mutex:** Cả màn hình `OLED SSD1306` (`espressif/esp_lcd_ssd1306`, dùng font bitmap 8×8 nội bộ, không dùng LVGL để tiết kiệm RAM cho `NimBLE`) và driver `DS3231` (~100 dòng C tự viết) dùng chung một `i2c_master_bus_handle_t`. Mọi thao tác đọc/ghi I2C từ task FSM (hiển thị OLED) và task BLE (`CMD_SYNC_TIME`) đều được bảo vệ bằng `SemaphoreHandle_t` (Mutex) trong `hal_i2c.c` để tránh xung đột bus.
- **Đọc bàn phím cảm ứng `TTP229` (`hal_keypad_ttp229.c`):** Giao tiếp nối tiếp 2 dây không chặn (*non-blocking*): phát 16 xung `SCL` để đọc trạng thái phím trên `SDO` và ánh xạ thành ký tự `'0'..'9'`, `'*'`, `'#'`. Khi vào Deep-sleep (`hal_sleep.c`), chân `SDO` (`GPIO 26`) được cấu hình làm nguồn đánh thức `EXT0` và nút Setup (`GPIO 36`) làm nguồn đánh thức `EXT1`.
- **Điều khiển cơ cấu chốt (`hal_lock_tb6612.c`):** Tuân thủ trình tự an toàn 4 bước: (1) kéo `GPIO 19 = HIGH` đóng MOSFET `IRF9540N` cấp 6V → (2) bật `STBY` và xuất chiều quay thuận/nghịch trên `AIN1/AIN2` + PWM `PWMA` trong thời gian hành trình `T_travel` → (3) phanh ngắn và hạ `STBY = LOW` → (4) kéo `GPIO 19 = LOW` cắt hoàn toàn nguồn 6V.
- **Lọc nhiễu và hiệu chuẩn đo lường (`hal_io.c`):** Cảm biến cửa `Reed Switch` (`GPIO 35`) áp dụng lọc chống dội phần mềm cố định **`50 ms`** qua `esp_timer.h`; điện áp pin trên `ADC1_CH6` (`GPIO 34`) đọc bằng `esp_adc/adc_oneshot.h` kết hợp đường cong hiệu chuẩn `esp_adc/adc_cali.h` và nhân hệ số cầu phân áp `×2` để trả về đơn vị `mV`.

## 4.3 Thiết kế Máy trạng thái hữu hạn (`lock_fsm`)

Lớp điều phối lõi `lock_fsm` (`firmware/main/lock_fsm.c`) vận hành theo chu kỳ vòng lặp `20 ms`, áp dụng mô hình **FSM tất định gồm 7 trạng thái chốt cứng** cùng pha khởi tạo `BOOT_INIT`:

| Trạng thái | Vai trò và hành vi chính | Điều kiện chuyển trạng thái chính |
| :--- | :--- | :--- |
| **`SLEEP`** | Ngủ sâu tiết kiệm năng lượng (Deep-sleep), ngắt OLED và động lực. | Đánh thức qua `TTP229 SDO` hoặc nút `Setup` → `BOOT_INIT`. |
| **`INPUT`** | Bật quảng bá BLE (`30s`), nhận chuỗi phím từ `TTP229` (`*` xóa đệm, timeout `10s`). | Nhấn `#` → `VERIFY`; Owner App kết nối → `BLE_SYNC`; giữ nút `Setup >= 3s` → `SETUP_PROVISION`; hết timeout → `SLEEP`. |
| **`VERIFY`** | Kiểm tra `RTC_TAMPER` 3 bước → phân luồng `6 số` (Master PIN) hoặc `9 số` (Offline PIN) → ghi Audit Log & zeroize bộ đệm PIN. | Hợp lệ → `UNLOCK`; sai đủ 5 lần liên tiếp → `LOCKOUT`; sai chưa đủ 5 lần → `INPUT`. |
| **`UNLOCK`** | Mở chốt N20, theo dõi Reed Switch (`50 ms` debounce), đếm ngược **Auto-Relock `5s`** khi cửa khép kín rồi đóng chốt lại. | Đóng chốt xong & hết phiên BLE → `SLEEP` / `INPUT`; App kết nối trong lúc mở → `BLE_SYNC`. |
| **`LOCKOUT`** | Khóa tạm thời bàn phím (`60s` đợt 1, `300s` từ đợt 2 trở đi), bật còi cảnh báo. | Hết thời gian phạt → `INPUT`; Owner App kết nối → `BLE_SYNC` (cho phép `CMD_UNLOCK` gỡ khóa). |
| **`SETUP_PROVISION`** | Chế độ ghép nối ban đầu: quảng bá `StateFlag = 0x00`, hiển thị Passkey 6 số lên OLED, chờ `CMD_PROVISION_CONFIRM`. | Provisioning thành công → `INPUT`; quá hạn `120s` hoặc lỗi → `SLEEP`. |
| **`BLE_SYNC`** | Xử lý phiên quản trị BLE đã xác thực (`LE SC + ENC_MITM + EtM`) thông qua cầu nối `app_ble_bridge.c`. | Nhận `CMD_UNLOCK` → `UNLOCK`; nhận `CMD_UNPAIR` → `SETUP_PROVISION`; ngắt kết nối / 3 lỗi HMAC → `INPUT` / `LOCKOUT`. |

```mermaid
stateDiagram-v2
    [*] --> BOOT_INIT: Cấp nguồn / Wakeup
    BOOT_INIT --> SETUP_PROVISION: Chưa Provision / Giữ Setup >= 3s
    BOOT_INIT --> LOCKOUT: Còn hạn Lockout
    BOOT_INIT --> INPUT: Wakeup bởi phím (Bật BLE Adv 30s)
    BOOT_INIT --> SLEEP: Không có tác vụ

    SLEEP --> BOOT_INIT: TTP229 SDO / Nút Setup
    INPUT --> VERIFY: Nhấn '#'
    INPUT --> BLE_SYNC: Owner App kết nối BLE
    INPUT --> SETUP_PROVISION: Giữ Setup >= 3s
    INPUT --> SLEEP: Hết timeout 10s & BLE Adv 30s

    VERIFY --> UNLOCK: Master PIN (6d) / Offline PIN (9d) hợp lệ
    VERIFY --> LOCKOUT: Sai liên tiếp đủ 5 lần (60s -> 300s)
    VERIFY --> INPUT: Sai PIN / Hết hạn / Blacklist / RTC_TAMPER

    UNLOCK --> SLEEP: Cửa đóng + Hết 5s Auto-Relock -> Khóa xong
    UNLOCK --> INPUT: Đóng chốt xong, còn tác vụ
    UNLOCK --> BLE_SYNC: Owner App kết nối

    LOCKOUT --> INPUT: Hết thời gian phạt
    LOCKOUT --> BLE_SYNC: Owner App kết nối (Gỡ khóa)

    SETUP_PROVISION --> INPUT: CMD_PROVISION_CONFIRM thành công
    SETUP_PROVISION --> SLEEP: Timeout 120s / Hủy

    BLE_SYNC --> UNLOCK: CMD_UNLOCK hợp lệ
    BLE_SYNC --> SETUP_PROVISION: CMD_UNPAIR hợp lệ
    BLE_SYNC --> INPUT: Ngắt BLE / >= 3 lỗi HMAC
    BLE_SYNC --> LOCKOUT: Ngắt BLE khi còn Lockout
```

> **[ĐỂ HÌNH ẢNH Ở ĐÂY: Hình 4.2 — Sơ đồ chuyển trạng thái tổng thể FSM và lưu đồ chi tiết bên trong trạng thái VERIFY / UNLOCK (từ ThietKe_FSM.md)]**

### Nguyên tắc an toàn phần mềm (*Fail-Safe Default*)
- Mọi biến cho phép mở chốt (`allow_unlock`) luôn khởi tạo bằng `false` trước khi xác minh.
- Bộ đệm chứa chuỗi phím PIN được xóa trắng bộ nhớ (*zeroize*) ngay lập tức sau khi hàm xác minh trả về, bất kể thành công hay thất bại.
- Giám sát cạy cửa: nếu cửa đang ở trạng thái khóa nhưng `Reed Switch` đột ngột báo mở, hệ thống lập tức ghi sự kiện `0x09 (DOOR_FORCED_OPEN)` vào Audit Log và phát còi báo động.

## 4.4 Tổ chức lưu trữ bền vững trên NVS Flash (`sl_storage_nvs.c`)

Toàn bộ dữ liệu trạng thái và bảo mật được lưu trữ bền vững trong phân vùng `NVS` của ESP32 với kích thước cố định (không cấp phát động, phù hợp chuẩn MISRA-C):

| Tập dữ liệu trên NVS | Dung lượng tối đa | Kích thước bản ghi | Mục đích sử dụng |
| :--- | :--- | :--- | :--- |
| **Credential & Khóa** | 1 bộ | `Master_Seed (32B)` + `PBKDF2 Hash (32B)` + `Salt (16B)` | Lưu bí mật gốc của khóa và băm Master PIN 6 chữ số. |
| **Active Whitelist `W`** | `199` mục | `16B/mục` (`PinHash_8B \| EndHour \| PinType \| pad`) | Lưu các mã Offline PIN đã kích hoạt hợp lệ (Pha 1 tra nhanh). |
| **Used One-time Set `U`** | `32` mục | `12B/mục` (`PinHash_8B \| ExpireHour`) | Chống dùng lại mã *One-time* sau khi đã mở thành công 1 lần. |
| **Blacklist `B`** | `32` mục | `12B/mục` (`PinHash_8B \| ExpireHour`) | Lưu các mã bị chủ nhà thu hồi trước hạn qua `CMD_BLACKLIST_PIN`. |
| **Audit Log Ring Buffer** | `200` bản ghi | `20B/bản ghi` (`4.000B`) + `anchor_chain_hash (8B)` | Bộ đệm vòng lưu lịch sử sự kiện có móc nối chuỗi băm `SHA-256`. |
| **Trạng thái bảo vệ** | 1 bản ghi | `failed_attempts`, `lockout_stage`, `lockout_until_utc`, `last_valid_utc`, `rtc_trusted` | Bảo toàn trạng thái Lockout và `RTC_TAMPER` ngay cả khi bị rút nguồn reset. |

## 4.5 Thiết kế Ứng dụng Chủ nhà (`Flutter Owner App`)

Ứng dụng phía chủ nhà (thư mục `tv2-flutter-app/app/`) được phát triển bằng **Flutter (Dart)** với 3 gói thư viện chốt cứng:
- **`flutter_blue_plus`:** Quét thiết bị (`SLOCK-XXXX`), thiết lập OS Bonding, thương lượng `MTU = 247` và giao tiếp trên hai đặc tính `RX_CMD` / `TX_RESP`.
- **`pointycastle`:** Hiện thực đầy đủ `HKDF-SHA256`, `AES-128-CBC`, `HMAC-SHA256`, `AES-256-GCM` và mạng `Feistel 30-bit` khớp 100% với firmware C.
- **`flutter_secure_storage`:** Lưu trữ `Master_Seed` trong Android Keystore / iOS Keychain (không ghi ra log hay hiển thị trên giao diện); mã hóa cơ sở dữ liệu sổ khách cục bộ bằng `AES-256-GCM`.

Ứng dụng tách rõ tầng vận chuyển (`LockTransport`) khỏi tầng mật mã và nghiệp vụ (`LockClient`, `PairingService`), cho phép kiểm thử toàn bộ giao diện, ghép đôi, đồng bộ giờ, cảnh báo `RTC_TAMPER` và phát hiện sửa log ngay cả trên chế độ khóa giả lập (`--dart-define=DEMO=true`) trước khi ghép với phần cứng thật.

> **[ĐỂ HÌNH ẢNH Ở ĐÂY: Hình 4.3 — Ảnh chụp các màn hình chính của Flutter Owner App: (a) Sinh Offline Time-PIN 9 số, (b) Danh sách Audit Log & kết quả xác minh Hash-Chain, (c) Banner cảnh báo RTC_TAMPER & Trạng thái pin]**

---

# CHƯƠNG 5: THIẾT KẾ AN TOÀN & BẢO MẬT

> **[VAI TRÒ CỦA CHƯƠNG 5]**  
> Đây là **chương trọng tâm tạo nên chiều sâu học thuật và điểm khác biệt lớn nhất** của dự án `Smart_Lock`. Chương 5 trình bày tường minh cơ sở toán học mật mã, quy ước giao thức nhị phân và các cơ chế phòng thủ chiều sâu nhằm giải quyết trọn vẹn 4 bài toán an ninh cốt lõi: *(1) sinh mã theo giờ không cần mạng, (2) bảo mật kênh BLE chống nghe lén/phát lại, (3) chống tấn công vật lý vào đồng hồ RTC và (4) bảo toàn tính chống chối bỏ của nhật ký.*

## 5.1 Hệ phân cấp khóa và Quy ước Thứ tự Byte (Endianness)

### Quy ước Endianness chốt cứng đa nền tảng
Để đảm bảo tương thích tuyệt đối giữa ESP32 (C), Flutter (Dart) và Python Reference Engine:
- **Little-Endian (LE):** Áp dụng cho toàn bộ trường số nguyên nhiều byte trong Payload nhị phân của gói tin BLE và cấu trúc Audit Log (`device_id`, `batt_mv`, `log_id`, `timestamp_utc`, `start_idx`, `expire_hour_utc`).
- **Big-Endian (BE / Network Byte Order):** Áp dụng cho toàn bộ dữ liệu đầu vào của các hàm mật mã (`HKDF`, `HMAC`, `Feistel`, `PinHash_8B`).

### Hệ phân cấp khóa (`HKDF-SHA256`, RFC 5869)
Tại bước ghép đôi ban đầu (`Provisioning`), chính **ESP32** sinh khóa gốc `Master_Seed` dài **32 byte** bằng bộ sinh số ngẫu nhiên thật phần cứng (`esp_fill_random()`). Từ `Master_Seed` và `salt = uint32_BE(device_id)` (4 byte cuối địa chỉ MAC BLE), cả khóa và ứng dụng cùng dẫn xuất độc lập 3 khóa chức năng (tách biệt hoàn toàn miền sử dụng *domain separation*):

- **`K_ENC` (16 byte):** `HKDF-SHA256(Master_Seed, salt, info = "BLE_ENC_V1", L = 16)` — Mã hóa `AES-128-CBC` tầng BLE.
- **`K_MAC` (32 byte):** `HKDF-SHA256(Master_Seed, salt, info = "BLE_MAC_V1", L = 32)` — Tính `HMAC-SHA256` xác thực gói BLE.
- **`K_PIN` (32 byte):** `HKDF-SHA256(Master_Seed, salt, info = "PIN_FEISTEL_V1", L = 32)` — Khóa gốc sinh/giải mã Offline Time-PIN và băm `PinHash_8B`.

## 5.2 Thuật toán Offline Time-PIN (Feistel 30-bit + Cycle-Walking)

### Nguyên lý cấu trúc bản rõ 30-bit (`P`)
Với mốc thời gian bắt đầu tính theo giờ UTC: $T = \lfloor \text{unix\_utc} / 3600 \rfloor$, hệ thống sinh khóa phiên gắn chặt với từng thiết bị và từng giờ:

$$K_T = \text{HMAC-SHA256}\big(K_{\text{PIN}},\; \text{"PIN\_TWEAK"} \parallel \text{uint32\_BE}(\text{device\_id}) \parallel \text{uint32\_BE}(T)\big)$$

Bản rõ 30-bit $P$ (MSB $\rightarrow$ LSB) được đóng gói chặt chẽ như sau:
- **Bit `29` (1 bit):** Bit đệm cố định `0`.
- **Bits `28..19` (10 bit):** `d` — Thời hạn hiệu lực (`1..672` giờ đối với mã *Duration*; `0` đối với *One-time* và *Permanent*).
- **Bits `18..17` (2 bit):** `type` — Loại mã (`0b00` = Duration, `0b01` = One-time, `0b10` = Permanent; `0b11` không hợp lệ).
- **Bits `16..0` (17 bit):** `AuthTag` — Thẻ xác thực rút gọn 17 bit từ `HMAC-SHA256(K_T, "AUTH" || uint16_BE(d) || uint8(type))`.

### Mã hóa 6 vòng Feistel cân bằng và Cycle-Walking
Để biến đổi khối 30-bit $P$ thành đúng mã **9 chữ số thập phân** ($C \in [0,\; 999\,999\,999]$) mà vẫn bảo toàn tính song ánh (*bijection*) có thể giải mã ngược:
1. Tách $X$ thành hai nửa 15-bit: $L = (X \gg 15)\ \&\ \text{0x7FFF}$ và $R = X\ \&\ \text{0x7FFF}$.
2. Lặp 6 vòng ($i = 0 \dots 5$) với hàm vòng sử dụng `HMAC-SHA256(K_T, "F" || uint8(i) || uint16_BE(half))` lấy 15 bit thấp XOR xen kẽ vào $L$ (vòng chẵn) và $R$ (vòng lẻ).
3. **Cycle-Walking:** Vì không gian 30-bit ($2^{30} = 1\,073\,741\,824$) lớn hơn nhẹ so với $10^9$, nếu kết quả sau 6 vòng $\ge 1\,000\,000\,000$, hệ thống tiếp tục đưa kết quả đó qua chu kỳ mã hóa 6 vòng kế tiếp cho đến khi thu được $C < 10^9$ (kỳ vọng trung bình chỉ `~1,07` lượt lặp). Khi giải mã, ESP32 chạy ngược thứ tự vòng ($i = 5 \dots 0$) cho đến khi thu được ứng viên $P' < 10^9$ và kiểm tra bit đệm, tính hợp lệ của `(type, d)` cùng so sánh `AuthTag` theo thời gian hằng (*constant-time*).

Với cấu hình cố định `AuthTag = 17-bit` (`enable_variance = false`), xác suất đoán trúng ngẫu nhiên trong cửa sổ 24 giờ chỉ khoảng $\text{FAR} \approx 1 / 62\,893$ (tương đương trung bình $\approx 21{,}8$ ngày nhập liên tục kết hợp cơ chế Lockout).

### Quy trình xác minh PIN 2 pha và bảo vệ Master PIN
- **Offline Time-PIN (9 số):** Trước hết tính định danh ẩn danh `PinHash_8B = SHA-256(K_PIN || uint32_BE(C))[0..7]` (`pin_short_id` là 4 byte đầu để App ánh xạ tên khách).
  - *Pha 1 (Tra cứu cục bộ nhanh):* Kiểm tra `Blacklist B` (từ chối ngay nếu có) → `Used One-time U` (từ chối nếu đã dùng) → `Active Whitelist W` (mở ngay nếu còn hạn).
  - *Pha 2 (Kích hoạt lần đầu trong cửa sổ 24 giờ):* Chỉ chạy khi `rtc_trusted == true`; giải mã thử trên tối đa 24 mốc giờ $[t_{\text{now}} - 23 \dots t_{\text{now}}]$. Nếu hợp lệ: ghi vào `U` (nếu *One-time*) hoặc `W` (nếu *Duration*/*Permanent*) rồi mở cửa.
- **Master PIN (6 số):** Lưu trên NVS dưới dạng **`PBKDF2-HMAC-SHA256`** với `Salt = 16 byte` ngẫu nhiên từ TRNG và `10.000` vòng lặp (`mbedtls_pkcs5_pbkdf2_hmac_ext()`), so sánh thời gian hằng để chống đọc trộm Flash và chống tấn công đo thời gian (*timing attack*).

> **[ĐỂ HÌNH ẢNH Ở ĐÂY: Hình 5.1 — Sơ đồ cấu trúc 30-bit bản rõ P, mạng Feistel 6 vòng + Cycle-Walking và lưu đồ xác minh 2 pha trên ESP32]**

## 5.3 Giao thức BLE lai 2 lớp (GATT Profile & Encrypt-then-MAC)

### Lớp 1: Bảo mật tầng liên kết (`NimBLE`)
- Chế độ **Owner-Only (`Max Bonds = 1`)**, quảng bá 30 giây sau khi đánh thức, phát kèm `StateFlag` (`0x00` chưa ghép đôi / `0x01` đã ghép đôi).
- Bắt buộc **BLE 4.2 LE Secure Connections (`LE SC`) + Passkey 6 chữ số hiển thị trên OLED + `ENC_MITM`** trên cả hai đặc tính `RX_CMD` (Write) và `TX_RESP` (Notify) thuộc Service UUID `7A100001-4E2B-4C8F-9A3D-8F1C2B3D4E5F`.

### Lớp 2: Bảo mật tầng ứng dụng (`Mode B: Encrypt-then-MAC`)
Nhằm ngăn chặn ngay cả kịch bản thiết bị điện thoại bị chiếm quyền hoặc tấn công phát lại tầng ứng dụng, mọi lệnh quản trị đều áp dụng khung nhị phân **Mode B**:

$$\text{Frame} = \text{Header}[4\text{B}] \;\parallel\; \text{IV}[16\text{B}] \;\parallel\; \text{Ciphertext}[16..128\text{B}] \;\parallel\; \text{HMAC\_Tag}[16\text{B}]$$

- Trước mỗi lệnh Mode B, App phải gửi `CMD_HELLO (0x10)` để nhận `RESP_NONCE (0x90)` chứa **Nonce 16 byte** từ HW TRNG (thời hạn `< 10 giây`, **dùng đúng 1 lần** rồi xóa ngay lập tức sau khi kiểm tra).
- `Ciphertext` mã hóa bằng `AES-128-CBC(K_ENC, IV, PKCS#7(Plaintext))`.
- `HMAC_Tag` là 16 byte đầu của `HMAC-SHA256(K_MAC, Header || Nonce || IV || Ciphertext)`, được kiểm tra **trước khi giải mã** theo thời gian hằng. Nếu sai HMAC/khung 3 lần liên tiếp, khóa trả mã `0x08 (ERR_RATE_LIMITED)` và chủ động ngắt kết nối BLE.

### Bảng tóm tắt các lệnh BLE cốt lõi

| Opcode | Tên lệnh | Chiều | Chế độ | Vai trò |
| :--- | :--- | :--- | :---: | :--- |
| `0x01` / `0x81` | `CMD_PROVISION_INIT` / `RESP_PROVISION_SEED` | App ↔ Lock | Mode A | Khởi tạo ghép đôi, ESP32 cấp `Master_Seed (32B) \| confirm_nonce (16B) \| device_id (4B)`. |
| `0x02` | `CMD_PROVISION_CONFIRM` | App → Lock | Mode B | Chứng minh quyền sở hữu khóa (*Proof-of-Possession*) trước khi hoàn tất ghép đôi. |
| `0x10` / `0x90` | `CMD_HELLO` / `RESP_NONCE` | App ↔ Lock | Mode A | Cấp Nonce 16B phiên mới kèm `lock_state`, `rtc_trusted` và `anchor_chain_hash[8B]`. |
| `0x20` | `CMD_UNLOCK` | App → Lock | Mode B | Mở khóa trực tiếp từ Owner App (kiêm gỡ Lockout nếu có). |
| `0x21` | `CMD_SYNC_TIME` | App → Lock | Mode B | Ghi giờ UTC mới xuống `DS3231`, xóa cờ `OSF`, khôi phục `rtc_trusted = true`. |
| `0x22` / `0xA2` | `CMD_GET_LOGS` / `RESP_LOGS` | App ↔ Lock | Mode B | Kéo nhật ký phân trang tối đa **6 bản ghi/gói** (`164B < 182B` tại `MTU >= 185B`). |
| `0x23` / `0x24` | `CMD_CHANGE_MASTER_PIN` / `CMD_BLACKLIST_PIN` | App → Lock | Mode B | Đổi Master PIN 6 chữ số / Thu hồi sớm một Offline PIN. |
| `0x30` | `CMD_UNPAIR` | App → Lock | Mode B | Hủy ghép đôi có xác thực và xóa sạch `Master_Seed`, khóa dẫn xuất, Bond ở cả hai đầu. |

> **[ĐỂ HÌNH ẢNH Ở ĐÂY: Hình 5.2 — Cấu trúc khung gói tin BLE Mode B (Encrypt-then-MAC) và Biểu đồ trình tự (Sequence Diagram) phiên trao đổi CMD_HELLO → CMD_UNLOCK / CMD_GET_LOGS]**

## 5.4 Các cơ chế phòng thủ chủ động

### 1. Chống tấn công Brute-Force bàn phím (`FR-12`)
Hệ thống duy trì bộ đếm `failed_attempts` và `lockout_stage` bền vững trên NVS:
- Đạt **5 lần nhập sai liên tiếp**: khóa bàn phím **`60 giây`**, bật còi cảnh báo, ghi log `0x05 (LOCKOUT_TRIGGERED)`.
- Nếu tiếp tục sai thêm **5 lần liên tiếp** mà không có lần mở hợp lệ xen giữa: nâng thời gian phạt lên **`300 giây` (5 phút)** cho toàn bộ các đợt kế tiếp. Chỉ khi mở khóa thành công bằng PIN hợp lệ hoặc `CMD_UNLOCK`, bộ đếm mới được đặt lại về `0`.

### 2. Chống tấn công giả mạo thời gian trên `DS3231` (`FR-14`)
Vì thuật toán Offline Time-PIN phụ thuộc vào đồng hồ cục bộ, kẻ gian có thể tháo pin cúc áo CR2032 để đặt lại thời gian về năm 2000 hoặc can thiệp bus I2C tua ngược giờ nhằm tái sử dụng mã hết hạn. ESP32 triển khai quy trình phòng thủ 3 bước (chạy ngay khi khởi động và trước mọi lần xác minh PIN):
1. **Phát hiện bất thường 3 lớp:** (a) lỗi I2C NACK/timeout khi đọc `DS3231`; (b) bit 7 thanh ghi trạng thái `0x0F` (`OSF == 1` — bộ dao động từng dừng); (c) kiểm tra đơn điệu thời gian so với mốc `last_valid_utc` lưu trên NVS (phát hiện thời gian chạy lùi hoặc trước mốc biên dịch `2026-01-01`).
2. **Phản ứng an toàn *Fail-Closed*:** Lưu bền vững `rtc_trusted = false` vào NVS, ghi log `0x08 (RTC_TAMPER)`, hiển thị `RTC ERR - SYNC BLE` trên OLED. **Chặn tuyệt đối** toàn bộ mã *Duration*, *One-time* và Pha 2; nhưng **vẫn giữ quyền truy cập khẩn cấp** cho các mã *Permanent* đã nằm trong Whitelist `W`, Master PIN 6 số, chủ nhà qua BLE và chìa cơ.
3. **Khôi phục có xác thực:** Duy nhất lệnh `CMD_SYNC_TIME` đã qua xác thực BLE 2 lớp mới được phép ghi giờ UTC mới xuống `DS3231`, xóa `OSF = 0` và mở lại `rtc_trusted = true`.

### 3. Bảo toàn tính nguyên vẹn Audit Log bằng chuỗi băm `SHA-256` (`FR-13`)
Mỗi bản ghi Audit Log có kích thước cố định **20 byte**:
`log_id (2B) || timestamp_utc (4B) || event_type (1B) || result_code (1B) || pin_short_id (4B) || chain_hash (8B)`

Trong đó:
$$\text{chain\_hash}_k = \text{SHA-256}\big(\text{chain\_hash}_{k-1}[8\text{B}] \;\parallel\; \text{record}_k[0..11]\big)[0..7]$$

Khi bộ đệm vòng đạt giới hạn 200 bản ghi và bản ghi thứ `201` ghi đè ô cũ nhất, ESP32 lưu lại `chain_hash[8B]` của bản ghi bị ghi đè vào biến bền vững **`anchor_chain_hash[8B]`** trên NVS và trả về trong gói `RESP_NONCE`. Nhờ đó, Flutter App luôn xác minh được sự liên tục của chuỗi băm mà không bị đứt gãy do quay vòng bộ nhớ; bất kỳ sửa đổi nào dù chỉ **1 byte** trên Flash đều bị phát hiện tức thì.

---

# CHƯƠNG 6: TRIỂN KHAI, KIỂM THỬ & ĐÁNH GIÁ KẾT QUẢ

> **[VAI TRÒ CỦA CHƯƠNG 6]**  
> Chương 6 là **bằng chứng thực nghiệm khép lại vòng lặp thiết kế**: chứng minh các giải pháp kiến trúc và bảo mật ở Chương 3–5 không dừng trên giấy mà đã được hiện thực hóa, kiểm chuẩn chất lượng mã nguồn, đối chiếu đa nền tảng, thử thách bằng 4 kịch bản tấn công và vận hành trên phần cứng ESP32 thật theo đúng các chỉ tiêu SLA ở Chương 2.

## 6.1 Đảm bảo chất lượng mã nguồn theo chuẩn MISRA-C:2012

Toàn bộ mã nguồn lõi bảo mật trong `firmware/components/sl_sec/` tuân thủ nghiêm ngặt chuẩn **MISRA-C:2012** (không dùng cấp phát động `malloc`/`free`, kiểm tra biên mảng tường minh, ép kiểu an toàn, không dùng VLA) và được kiểm tra tự động qua hai lớp:
1. **Biên dịch chặt C11 kèm bộ dò lỗi bộ nhớ:** `-std=c11 -Wall -Wextra -Werror -Wpedantic -Wconversion -Wsign-conversion -Wshadow -Wstrict-prototypes -Wmissing-prototypes -Wvla -Wundef -Wcast-qual -fno-common` kết hợp **AddressSanitizer (ASan)** và **UndefinedBehaviorSanitizer (UBSan)** trên bộ Unity Host Tests.
2. **Phân tích tĩnh chuyên sâu:** `cppcheck --enable=all --std=c11 --inline-suppr --error-exitcode=1 --addon=misra`.

Mọi lời gọi API thư viện bên thứ ba của ESP-IDF (`mbedtls`, `nvs_flash`, `esp_nimble`) được cô lập qua các hàm bọc mỏng (*thin wrapper*) và chỉ phát sinh **5 mục ngoại lệ có kiểm soát** được ghi nhận đầy đủ lý do và biện pháp bù trừ trong [misra_deviations.md](file:///home/haianh/Desktop/HTN/Smart_Lock/docs/misra_deviations.md) (`DEV-000` đến `DEV-004`).

## 6.2 Kiểm thử tương thích đa nền tảng (Cross-Language Test Vectors)

Để triệt tiêu rủi ro sai lệch thuật toán hoặc sai Endianness giữa 3 ngôn ngữ lập trình khác nhau, `Python Reference Engine` (`tools/ref_crypto/smartlock_ref.py`, `gen_vectors.py`) tự động sinh bộ dữ liệu chuẩn **`tests/vectors/crypto_vectors_v1.json`** bao phủ toàn bộ 5 nhóm phép toán:
1. Dẫn xuất khóa `HKDF-SHA256` (`K_ENC`, `K_MAC`, `K_PIN`).
2. Mã hóa & giải mã `Feistel 30-bit` + `Cycle-Walking` (Duration, One-time, Permanent và các ca biên phải lặp Cycle-Walking nhiều lượt).
3. Tính định danh `PinHash_8B` và `pin_short_id`.
4. Đóng gói & mở gói khung BLE Mode B (`AES-128-CBC` + `HMAC-SHA256`).
5. Chuỗi băm Audit Log 20 byte (bao gồm kịch bản quay vòng `anchor_chain_hash`).

**Kết quả kiểm thử tự động:**
- **Python (`pytest`):** Đạt 100%.
- **Firmware C (`firmware/host_tests/` — Unity + ASan/UBSan):** Các suite `test_sl_crypto.c`, `test_sl_offline_pin.c`, `test_sl_ble_proto.c`, `test_sl_storage_mock.c` khớp **100% từng byte** với bộ vector chuẩn.
- **Flutter Dart (`tv2-flutter-app/app/test/`):** Vượt qua sạch sẽ **134 unit & widget tests** cùng `flutter analyze` không có cảnh báo, khớp 100% từng byte với vector chuẩn.

> **[ĐỂ HÌNH ẢNH Ở ĐÂY: Hình 6.1 — Ảnh chụp màn hình kết quả chạy Unit Tests: (a) Unity Host Tests + Cppcheck MISRA-C trên C, (b) 134/134 Flutter Tests trên Dart, (c) Pytest trên Python Reference]**

## 6.3 Kết quả kiểm thử 4 kịch bản tấn công (`NFR-06`)

| Kịch bản tấn công | Mô tả thao tác tấn công mô phỏng | Kết quả hệ thống phản ứng | Trạng thái |
| :--- | :--- | :--- | :---: |
| **Attack 1: BLE Replay & Bit-Flip** | Bắt lại gói `CMD_UNLOCK` hợp lệ trước đó và gửi phát lại; hoặc đảo 1 bit trên Header / IV / Ciphertext / HMAC Tag. | Từ chối ngay lập tức với mã `0x02 (ERR_NONCE_INVALID)` hoặc `0x03 (ERR_HMAC_FAILED)`; ghi nhật ký `0x06 (BLE_REPLAY_REJECTED)`; ngắt kết nối sau 3 lỗi liên tiếp. | **ĐẠT** |
| **Attack 2: Brute-Force bàn phím** | Nhập sai mật khẩu `000000#` 5 lần liên tiếp, chờ hết phạt rồi tiếp tục sai thêm 5 lần nữa. | Đợt 1 kích hoạt khóa bàn phím `60s` + còi báo động + log `0x05`; đợt 2 tự động nâng thời gian khóa lên `300s`. | **ĐẠT** |
| **Attack 3: Giả mạo Audit Log** | Thay đổi 1 byte bất kỳ trên một bản ghi Audit Log lưu trong bộ nhớ NVS trước khi đồng bộ lên điện thoại. | Trình xác minh chuỗi băm `SHA-256` trên Flutter App phát hiện ngay vị trí gãy chuỗi và hiển thị cảnh báo toàn vẹn. | **ĐẠT** |
| **Attack 4: Giả mạo đồng hồ DS3231** | Tháo pin cúc áo CR2032 (`OSF == 1`) hoặc tua ngược thời gian đồng hồ nhỏ hơn `last_valid_utc`. | Ghi log `0x08 (RTC_TAMPER)`, hiển thị `RTC ERR - SYNC BLE`, chặn toàn bộ mã `Duration`/`One-time` và Pha 2; vẫn mở được bằng Master PIN/Permanent/BLE và khôi phục sạch sau `CMD_SYNC_TIME`. | **ĐẠT** |

## 6.4 Kịch bản thực nghiệm Demo 3 giai đoạn và Đánh giá đối chiếu SLA

Quy trình kiểm thử thực nghiệm trên board `ESP32-WROOM-32` thật được tổ chức theo 3 giai đoạn nối tiếp (chi tiết tại [HUONG_DAN_CHAY_DEMO.md](file:///home/haianh/Desktop/HTN/Smart_Lock/docs/HUONG_DAN_CHAY_DEMO.md)):

1. **Giai đoạn 1 — Kiểm tra từng ngoại vi (`CONFIG_SL_SELFTEST_MODE`):** Xác nhận OLED hiển thị rõ, đọc được giờ `DS3231` và điện áp `BAT:...mV` từ `ADC1`, kiểm tra LED Xanh/Đỏ, còi 5V, chu kỳ đóng/mở động cơ `N20` qua `TB6612FNG` + `IRF9540N`, và phản hồi từng phím chạm trên `TTP229`.
2. **Giai đoạn 2 — Vận hành ngoại tuyến (Offline Mode):**
   - Nhập Master PIN mặc định (`123456#`) → mở chốt, kiểm chứng **Auto-Relock `5s`** bằng cách mở/đóng `Reed Switch` (`GPIO 35`).
   - Sinh mã 9 số bằng `python3 tools/demo/gen_pin.py`: mã *Duration* mở được nhiều lần trong khung giờ; mã *One-time* mở được 1 lần duy nhất và bị báo `OTP USED` ở lần nhập thứ 2.
   - Nhập sai 5 lần liên tiếp → kích hoạt `LOCKED OUT!` (`60s`) kèm còi cảnh báo.
3. **Giai đoạn 3 — Ghép nối và điều khiển BLE thực tế:** Nhấn giữ nút Setup (`GPIO 36`) 3 giây → khóa xóa credential cũ, phát quảng bá `SLOCK-XXXX`, hiển thị `PASSKEY: XXXXXX` lên OLED và hoàn tất chu trình ghép nối / đồng bộ giờ / kéo log với kịch bản HIL (`tools/hil_test/test_ble_hil.py`) và Flutter App.

> **[ĐỂ HÌNH ẢNH Ở ĐÂY: Hình 6.2 — Loạt ảnh thực nghiệm Demo trên phần cứng: (a) Màn hình OLED ở chế độ SELFTEST & PASSKEY 6 số, (b) Log UART quá trình xác minh Offline Time-PIN & Auto-Relock 5s, (c) Kết quả chạy kịch bản BLE HIL]**

### Bảng tổng hợp đối chiếu kết quả thực tế so với SLA

| Chỉ tiêu (NFR) | Mục tiêu cam kết | Kết quả đạt được / Ghi nhận | Đánh giá |
| :--- | :--- | :--- | :---: |
| **Độ trễ mở khóa (`NFR-01`)** | `< 1.0 giây` | Phản hồi gần tức thì từ `#` đến kích hoạt `TB6612FNG` (`< 300 ms` kể cả tra Pha 2). | **ĐẠT** |
| **Truyền tải Audit Log BLE (`NFR-01`)** | 50 log `< 5.0 giây` | Phân trang `6 bản ghi/gói` (`164B < 182B`), truyền 50 log trong `9 gói` (~`< 2.0 giây`). | **ĐẠT** |
| **Dòng nghỉ nhánh động lực (`NFR-02`)** | `0 mA` | Ngắt hoàn toàn nguồn 6V cấp cho cầu H qua High-Side MOSFET `IRF9540N`. | **ĐẠT** |
| **Hạn mức NVS (`NFR-03`)** | `W<=199`, `U<=32`, `B<=32`, `200` log | Cố định kích thước tĩnh trong `sl_storage_nvs.c`, không cấp phát động. | **ĐẠT** |
| **Parity đa ngôn ngữ (`NFR-04`)** | 100% khớp C / Dart / Python | Khớp 100% toàn bộ bộ vector `crypto_vectors_v1.json`. | **ĐẠT** |
| **Chuẩn MISRA-C & 4 Attack (`NFR-05/06`)** | Không lỗi nghiêm trọng, chặn 4/4 tấn công | Sạch `cppcheck --addon=misra` (có deviation log), chặn 4/4 kịch bản tấn công. | **ĐẠT** |

---

# CHƯƠNG 7: KẾT LUẬN & HƯỚNG PHÁT TRIỂN

> **[VAI TRÒ CỦA CHƯƠNG 7]**  
> Chương 7 khép lại báo cáo bằng góc nhìn kỹ thuật khách quan: **khẳng định những giá trị cốt lõi đã hoàn thành** đối chiếu với mục tiêu Chương 1–2, đồng thời **thẳng thắn chỉ ra các giới hạn kỹ thuật hiện tại** và đề xuất lộ trình nâng cấp khả thi để tiến gần tới sản phẩm thương mại.

## 7.1 Kết quả đạt được

Đồ án đã hoàn thành thiết kế, xây dựng và kiểm chứng hệ thống khóa cửa thông minh ngoại tuyến **Smart_Lock** với các kết quả nổi bật:
1. **Hoàn thiện kiến trúc phần cứng ổn định cho ESP32:** Giải quyết bài toán sụt áp động cơ và hao pin bằng nguồn cách ly 2 nhánh `6V/3.3V` + mạch cắt nguồn MOSFET `IRF9540N` (`0 mA` dòng nghỉ), bố trí bảng chân GPIO an toàn cho `TTP229`, `OLED`, `DS3231`, `TB6612FNG + N20`, `Reed Switch` và `ADC1`.
2. **Xây dựng Firmware 4 lớp chuẩn công nghiệp:** Tách bạch `sl_hal`, `sl_storage`, `sl_sec`, `lock_fsm` trên `ESP-IDF v5.x`; áp dụng chuẩn **MISRA-C:2012** trên lõi bảo mật và đạt độ tương thích **100%** với ứng dụng Flutter và Python Reference Engine.
3. **Triển khai thành công mô hình bảo mật chiều sâu cho khóa ngoại tuyến:** Cấp mã theo khung giờ không cần Internet bằng **Feistel 30-bit + Cycle-Walking**, bảo vệ kênh BLE 2 lớp (`LE SC + EtM`), và phòng thủ thực tế trước Brute-Force, giả mạo đồng hồ `DS3231` và sửa đổi Audit Log.

## 7.2 Hạn chế tồn tại

Bên cạnh các kết quả đạt được, phiên bản nguyên mẫu hiện tại vẫn còn một số hạn chế kỹ thuật cần ghi nhận trung thực:
1. **Chưa phát hiện được tình trạng kẹt chốt cơ khí (`MOTOR_JAM`):** Động cơ `GA12-N20` hiện được điều khiển theo thời gian hành trình cố định (`T_travel`), chưa tích hợp công tắc hành trình hoặc cảm biến đo dòng để phát hiện chốt bị kẹt vật cản.
2. **Chưa kích hoạt mã hóa phần cứng eFuse trên board phát triển:** Theo chính sách an toàn trong giai đoạn phát triển, tính năng **Flash Encryption** và **NVS Encryption** bằng eFuse của ESP32 chưa được đốt vĩnh viễn lên board thử nghiệm.
3. **Vẫn tồn tại cờ biên dịch `SL_DEMO_MODE` phục vụ trình diễn:** Chế độ sử dụng seed cố định để kiểm thử ngoại tuyến độc lập chỉ dùng cho mục đích demo và bắt buộc phải tắt hoàn toàn khi triển khai cùng quy trình ghép đôi BLE thực tế.
4. **Hoàn thiện tích hợp tầng BLE thật trên Flutter App:** Một số lệnh bổ trợ (`CMD_BLACKLIST_PIN`, `CMD_UNLOCK`, `CMD_CHANGE_MASTER_PIN`) và cầu nối transport BLE thực tế trên ứng dụng di động cần tiếp tục hoàn thiện đồng bộ với các bài kiểm thử HIL đã đạt.

## 7.3 Hướng phát triển

- **Nâng cấp phần cứng & cơ khí:** Bổ sung công tắc hành trình (limit switch) hoặc mạch cảm biến dòng `INA219`/shunt cho động cơ `N20` để phát hiện `MOTOR_JAM`; thiết kế PCB tích hợp gọn gàng và gia công vỏ khóa kim loại đạt chuẩn lắp đặt thực tế.
- **Tăng cường bảo mật phần cứng (Production Hardening):** Kích hoạt **Secure Boot v2** và **Flash / NVS Encryption** bằng eFuse trên ESP32; xem xét bổ sung phần tử bảo mật phần cứng chuyên dụng (*Secure Element* như `ATECC608B`) để chống tấn công trích xuất vật lý mức sâu.
- **Mở rộng hệ sinh thái quản trị:** Hoàn thiện 100% tính năng BLE thật trên Flutter App, bổ sung hỗ trợ quản lý nhiều phòng/nhiều khóa trên một tài khoản chủ nhà và tùy chọn cầu nối *BLE-to-WiFi Gateway* rời cho các chủ nhà có nhu cầu giám sát từ xa.

---

# TÀI LIỆU THAM KHẢO

1. Espressif Systems, *ESP-IDF Programming Guide (v5.x) — NimBLE, mbedTLS, I2C Master Driver, NVS Flash, ADC Calibration*, https://docs.espressif.com/projects/esp-idf/
2. H. Krawczyk, P. Eronen, *HMAC-based Extract-and-Expand Key Derivation Function (HKDF)*, IETF RFC 5869, 2010.
3. M. Luby, C. Rackoff, *How to Construct Pseudorandom Permutations from Pseudorandom Functions*, SIAM Journal on Computing, 1988.
4. J. Black, P. Rogaway, *Ciphers with Arbitrary Finite Domains (Cycle-Walking)*, Topics in Cryptology — CT-RSA, Springer, 2002.
5. MISRA Limited, *MISRA C:2012 — Guidelines for the use of the C language in critical systems*, 2013.
6. Bluetooth SIG, *Bluetooth Core Specification v4.2 / v5.x — LE Secure Connections & GATT Profile*.
7. Analog Devices (Maxim Integrated), *DS3231 Extremely Accurate I2C-Integrated RTC/TCXO/Crystal Datasheet*.
8. Toshiba, *TB6612FNG Driver IC for Dual DC Motor Datasheet*; Tontek, *TTP229 16-Key Touch Pad Detector IC Datasheet*.
9. igloohome, *algoPIN™ Offline Access Technology Overview*, https://www.igloohome.co/
10. Các bài báo tham khảo trong thư mục `archinve/` của dự án: *Design and Implementation of an IoT-based Smart Door Lock System*; *LockEase Smart Door Security System*; *Revolutionizing Home Security: Advanced RFID Door Lock System*; *Smart Digital Door Lock for Home Automation*.

---

# PHỤ LỤC

- **Phụ lục A:** Sơ đồ đấu nối chi tiết toàn mạch — xem [Sodocha.md](file:///home/haianh/Desktop/HTN/Smart_Lock/Sodocha.md) và [DacTaPhanCung_SoDoChan.md](file:///home/haianh/Desktop/HTN/Smart_Lock/docs/PhanCung_ThuVienDriver/DacTaPhanCung_SoDoChan.md).
- **Phụ lục B:** Giao diện lập trình HAL chuẩn hóa (`sl_hal.h`) — xem [ThuVienDriver_GiaoTiepAPIHAL.md](file:///home/haianh/Desktop/HTN/Smart_Lock/docs/PhanCung_ThuVienDriver/ThuVienDriver_GiaoTiepAPIHAL.md).
- **Phụ lục C:** Nhật ký ngoại lệ MISRA-C:2012 (`DEV-000`–`DEV-004`) — xem [misra_deviations.md](file:///home/haianh/Desktop/HTN/Smart_Lock/docs/misra_deviations.md).
- **Phụ lục D:** Hướng dẫn biên dịch, nạp firmware và chạy Demo 3 giai đoạn — xem [HUONG_DAN_CHAY_DEMO.md](file:///home/haianh/Desktop/HTN/Smart_Lock/docs/HUONG_DAN_CHAY_DEMO.md).
