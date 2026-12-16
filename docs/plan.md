Kế hoạch làm bản Demo chạy được — Smart Lock (bám theo Sodocha.md)

IMPORTANT

Nguyên tắc: Lấy sơ đồ chân trong Sodocha.md và DacTaPhanCung_SoDoChan.md làm chuẩn (TTP229, động cơ N20, TB6612, MOSFET IRF9540N, pin 6V). Chỗ nào SPEC.md nói khác (keypad 4×4, servo MG996R…) thì tạm bỏ qua, sau này sửa tài liệu cho khớp với code.

0. Hiện trạng repo (mình đã kiểm tra)

Thư mục	Tình trạng	Cách xử lý

firmware/ (ESP-IDF, CMake)	Có code thật: sl_sec gồm crypto, Offline PIN, BLE proto, GATT và NVS (~3.900 dòng). main.c mới chỉ in ra log	Làm demo trong thư mục này

src/, include/, sources.mk, esp32_memory.ld	Toàn file rỗng 0 byte (khung kiểu Coursera)	Không đụng tới, sau này bạn quyết định giữ hay xóa

sl_hal (driver phần cứng)	Chưa có, mới có API trong ThuVienDriver_GiaoTiepAPIHAL.md	Viết mới

lock_fsm (máy trạng thái)	Chưa có, mới có thiết kế trong ThietKe_FSM.md	Viết mới

1. Cấu trúc code dự kiến

text

firmware/

├── components/

│   ├── sl_sec/                (đã có — chỉ dùng lại, hạn chế sửa)

│   └── sl_hal/                (MỚI — Lớp 1 HAL, API đúng theo sl_hal.h trong tài liệu)

│       ├── include/sl_hal.h

│       ├── include/sl_board_pins.h   ← toàn bộ GPIO theo Sodocha.md, 1 chỗ duy nhất

│       └── src/ hal_i2c.c, hal_oled.c (+font 8x8), hal_rtc_ds3231.c, hal_keypad_ttp229.c,

│                hal_lock_tb6612.c, hal_io.c (buzzer/LED/reed/setup/ADC), hal_sleep.c

└── main/

    ├── main.c                 (khởi tạo + vòng lặp chính 20 ms)

    ├── lock_fsm.c/.h          (Lớp 4 — 7 trạng thái theo ThietKe_FSM.md)

    ├── app_ble_bridge.c       (nối các callback của sl_ble_proto với FSM)

    ├── hal_selftest.c         (chế độ test phần cứng, bật/tắt bằng Kconfig)

    └── Kconfig.projbuild      (cờ DEMO_MODE, SELFTEST, DEEP_SLEEP, thời gian chạy motor…)

2. Ánh xạ chân dùng trong code (lấy từ Sodocha.md)

Chức năng	GPIO	Cách điều khiển trong code

I2C SDA/SCL (OLED 0x3C + DS3231 0x68)	21 / 22	driver/i2c_master.h, chung 1 bus, có mutex

TTP229 SCL / SDO	25 / 26	Tự phát 16 xung clock để đọc phím; SDO kéo LOW = có phím (dùng để đánh thức, EXT0)

MOSFET cấp nguồn motor (C1815 → IRF9540N)	19	HIGH = có nguồn, LOW = ngắt

TB6612 AIN1 / AIN2 / PWMA / STBY	13 / 14 / 18 / 27	Quay thuận/nghịch trong T_travel ms rồi ngắt MOSFET và STBY

Còi (C1815)	23	GPIO bật/tắt (còi chip loại tự kêu)

LED Xanh / Đỏ	16 / 17	GPIO

Đo áp pin (ADC1_CH6)	34	adc_oneshot + hiệu chuẩn, nhân 2 vì cầu phân áp 10k/10k

Cửa (Jumper test / Reed)	35	LOW = cửa đóng (cắm jumper), lọc dội 50 ms

Nút Setup	36	Active LOW, giữ ≥ 3 s; đánh thức qua EXT1

3. Các giai đoạn thực hiện (mỗi giai đoạn bạn nạp lên board kiểm tra rồi mới làm tiếp)

Giai đoạn 1 — Dựng HAL và chế độ test phần cứng

Viết sl_hal đầy đủ API theo tài liệu.

Chế độ SELFTEST: OLED hiện chữ → đọc và in giờ DS3231 → mỗi phím chạm hiện lên OLED và log → motor mở/đóng 1 lần → còi và LED nháy → in trạng thái jumper cửa, nút Setup và mV pin.

Đạt khi: bạn chạy idf.py flash monitor và từng ngoại vi đều phản hồi đúng (kiểm tra luôn dây nối và chiều quay motor).

Giai đoạn 2 — FSM chạy offline: bàn phím → mở khóa

lock_fsm với các trạng thái BOOT_INIT, SLEEP, INPUT, VERIFY, UNLOCK, LOCKOUT (SETUP_PROVISION và BLE_SYNC tạm để khung).

Nhập 6 số + # → Master PIN (PBKDF2, dùng sl_master_pin_verify).

Nhập 9 số + # → Offline Time-PIN (dùng sl_pin_verify, Pha 1 và Pha 2).

Khóa bàn phím 60 s → 300 s, tự khóa lại sau 5 s khi cửa đóng, cảnh báo DOOR_FORCED_OPEN, ghi Audit Log, kiểm tra RTC_TAMPER 3 bước.

Thêm script tools/demo/gen_pin.py (dùng lại smartlock_ref.py có sẵn) để sinh mã 9 số cho khách.

Đạt khi: nhập Master PIN mở được cửa; mã 9 số sinh từ script mở được; sai 5 lần thì bị khóa 60 s; rút jumper rồi cắm lại thì 5 s sau tự khóa.

Giai đoạn 3 — Nối BLE (dùng sl_ble_gatt có sẵn)

Hiện Passkey lên OLED; xử lý Provisioning, CMD_UNLOCK, CMD_SYNC_TIME, GET_LOGS, UNPAIR qua callback.

Kiểm thử bằng tools/hil_test/test_ble_hil.py có sẵn (hoặc dùng app Flutter nếu TV2 đã xong).

Giai đoạn 4 (tùy chọn) — Ngủ sâu (deep-sleep) và hoàn thiện

Bật deep-sleep với đánh thức EXT0 (TTP229) và EXT1 (nút Setup). Trong lúc demo và debug nên tắt mặc định để dễ xem log.

4. "Chế độ DEMO" (CONFIG_SL_DEMO_MODE) — vì chưa có App để provisioning

WARNING

Chế độ này chỉ để demo, không an toàn. Sau khi App Flutter provisioning thật chạy được thì tắt đi.

Lần khởi động đầu, nếu NVS chưa có Master_Seed: dùng một seed DEMO cố định (script Python cũng biết seed này để sinh mã 9 số), đặt Master PIN mặc định 123456.

Nếu DS3231 báo OSF = 1 (pin CR2032 mới lắp hoặc chưa từng đặt giờ): tự đặt giờ theo thời điểm build firmware để mã 9 số chạy được ngay, kèm cảnh báo trong log.

5. Giới hạn của bản demo

Không phát hiện được motor bị kẹt (MOTOR_JAM): N20 không có công tắc hành trình nên mở/đóng chỉ theo thời gian chạy (T_travel, mặc định khoảng 400 ms, chỉnh trong menuconfig).

Mình không nạp được lên board: mình viết code và cố gắng build; bạn nạp, chạy rồi gửi log cho mình.

Không tự commit: theo GEMINI.md, mình sẽ không tự chạy git commit, chỉ soạn sẵn nội dung commit message.

6. Câu hỏi cần bạn trả lời trước khi viết code

ESP-IDF: máy bạn đã cài ESP-IDF chưa, phiên bản bao nhiêu, cài ở đâu? (Trong sandbox mình chưa thấy idf.py.)

Map phím TTP229: bàn phím 16 ô in ký hiệu gì? Mình đề xuất: ô 1–9 → '1'..'9', ô 10 → *, ô 11 → 0, ô 12 → #, ô 13–16 chưa dùng.

Chế độ DEMO (seed cố định + Master PIN 123456 + tự đặt giờ RTC): bạn đồng ý không?

Còi là loại chip 5V tự kêu (chỉ cần cấp điện) đúng không, hay loại thụ động cần cấp PWM?
