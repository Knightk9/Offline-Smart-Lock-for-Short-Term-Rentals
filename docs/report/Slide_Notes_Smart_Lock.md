# KỊCH BẢN THUYẾT TRÌNH & DANH SÁCH HÌNH ẢNH CẦN CHÈN (`Smart_Lock`)

- **File PowerPoint đã dựng sẵn trên nền HUST:** [Smart_Lock_Presentation_HUST.pptx](file:///home/haianh/Desktop/HTN/Smart_Lock/docs/report/Smart_Lock_Presentation_HUST.pptx) (15 slide — giữ nguyên bộ nhận diện ĐH Bách Khoa Hà Nội từ file mẫu gốc).
- **Thời lượng dự kiến:** `12 – 15 phút` trình bày + `3 – 5 phút` Demo trực tiếp & Hỏi đáp (Q&A).

---

## Bản đồ 15 Slide & Danh sách Hình ảnh cần chèn vào khung `[ĐỂ HÌNH ẢNH Ở ĐÂY]`

| Slide | Tiêu đề Slide | Vai trò trong bài nói | Hình ảnh cần chèn vào ô đỏ đứt nét bên phải |
| :---: | :--- | :--- | :--- |
| **1** | Trang bìa HUST | Giới thiệu đề tài, học phần, 4 thành viên & GVHD | *(Không cần — đã có logo & họa tiết nền HUST)* |
| **2** | Nội dung trình bày (Agenda) | Định hướng lộ trình 6 phần cho hội đồng | *(Không cần — bố cục 6 thẻ trực quan)* |
| **3** | 1. Đặt vấn đề & Mục tiêu | Nêu nỗi đau homestay/lưu trú ngắn hạn & SLA cam kết | Hình minh họa homestay / khóa tham chiếu `igloohome` |
| **4** | 2. Khảo sát & Định vị giải pháp | Chứng minh lý do chọn ESP32 Offline thay vì Wi-Fi / AI / RFID | *(Không cần — đã dựng sẵn bảng so sánh 5 cột)* |
| **5** | 3. Kiến trúc tổng thể & Trust Boundary | Cho thấy tư duy phân tách vùng tin cậy vật lý & cấm UART plaintext | Sơ đồ khối tổng thể (xuất từ [SoDoKhoiChucNang.md](file:///home/haianh/Desktop/HTN/Smart_Lock/docs/ThietKeHeThong_FSM/SoDoKhoiChucNang.md)) |
| **6** | 4. Thiết kế Phần cứng & Nguồn cách ly | Điểm ăn tiền phần cứng: nguồn 6V/3.3V, tụ `>= 1000 µF`, MOSFET `IRF9540N` (`0 mA`), `TTP229` + `N20/TB6612FNG` | Ảnh chụp mạch thực tế & sơ đồ đấu chân theo [Sodocha.md](file:///home/haianh/Desktop/HTN/Smart_Lock/Sodocha.md) |
| **7** | 5. Kiến trúc Firmware 4 lớp & NVS | Chứng minh cấu trúc phần mềm sạch, tách HAL/NVS để unit test trên Host | Sơ đồ kiến trúc 4 lớp Firmware (từ [SoDoKhoiChucNang.md](file:///home/haianh/Desktop/HTN/Smart_Lock/docs/ThietKeHeThong_FSM/SoDoKhoiChucNang.md)) |
| **8** | 6. Thiết kế Máy trạng thái (`lock_fsm`) | Cho thấy luồng vận hành 7 trạng thái tất định, Auto-Relock 5s & Fail-Safe | Sơ đồ chuyển trạng thái FSM 7 trạng thái (từ [ThietKe_FSM.md](file:///home/haianh/Desktop/HTN/Smart_Lock/docs/ThietKeHeThong_FSM/ThietKe_FSM.md)) |
| **9** | 7. Bảo mật #1: Hệ khóa & Offline Time-PIN | Giải thích trực quan cách sinh mã 9 số theo giờ không cần Internet (Feistel 30-bit) | Sơ đồ cấu trúc 30-bit `P` và mạng Feistel 6 vòng + Cycle-Walking |
| **10** | 8. Bảo mật #2: Giao thức BLE Lai 2 lớp | Phòng thủ chiều sâu: `LE SC + Passkey` (tầng Link) + `Encrypt-then-MAC` (tầng App) | Sơ đồ khung gói Mode B & trình tự `CMD_HELLO -> RESP_NONCE -> CMD` |
| **11** | 9. Bảo mật #3: Phòng thủ tấn công thực tế | Tổng hợp 3 lớp phòng thủ: Brute-Force, `RTC_TAMPER` 3 bước, Audit Log Hash-Chain | *(Không cần — đã dựng sẵn bảng 3 bề mặt tấn công)* |
| **12** | 10. Ứng dụng Chủ nhà (Flutter App) | Thể hiện giao diện vận hành thực tế cho chủ nhà | Ảnh chụp 2–3 màn hình tiêu biểu của Flutter App |
| **13** | 11. Kiểm chuẩn chất lượng & Kiểm thử | Bằng chứng định lượng: MISRA-C:2012, 100% Test Vectors, 4/4 kịch bản tấn công | *(Không cần — đã dựng sẵn khung MISRA + bảng 4 Attack)* |
| **14** | 12. Kịch bản Demo, Hạn chế & Hướng phát triển | Dẫn vào phần Demo trực tiếp & đánh giá khách quan hạn chế | Ảnh mô hình Demo hoàn thiện / OLED hiển thị thực tế / QR video dự phòng |
| **15** | Cảm ơn & Hỏi đáp (Q&A) | Kết thúc trang trọng chuẩn HUST | *(Không cần — nền `THANK YOU !` HUST)* |
