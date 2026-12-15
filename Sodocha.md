====================================================================================================

                     [ KHỐI 1: NGUỒN PIN 6V, DIODE 1N5819 & ĐO MỨC PIN ]

====================================================================================================

  [4x Pin Đại (6V)] ──┬──(+)──[ Tụ hóa >=1000µF ]──┬────────────────────────> [6V_MOTOR]

                      │            │               ├──[10kΩ]──┬──[10kΩ]──GND

                      │           GND              │          ├──[100nF]─GND

                      │                            │          └──> [GPIO 34] (Đo áp pin ADC1)

                      │                            └──|>| (1N5819) ──────> [Chân VIN / 5V trên ESP32]

                      │                                (Vạch trắng quay về ESP32)

                      └──(-)─────────────────────────────────────────────> [GND CHUNG]



====================================================================================================

                         [ KHỐI 2: VI ĐIỀU KHIỂN ESP32-WROOM-32 (TYPE-C) ]

====================================================================================================

   [Cổng USB Type-C] <==> Cắm thẳng cáp vào máy tính nạp code & debug

   [GPIO 1 (TX0)] & [GPIO 3 (RX0)] ──> ĐỂ TRỐNG HOÀN TOÀN

   [Chân 3V3 trên ESP32] ──> [Đường ray đỏ (+) Breadboard] ──> [3.3V_LOGIC]

   [Chân GND trên ESP32] <── [Đường ray xanh (-) Breadboard] <── [GND CHUNG]



   --- BUS I2C CHUNG (KHỐI 3) ---                         --- CƠ CẤU CHỐT THANH NGANG (KHỐI 5) ---

   [GPIO 21 (SDA)] ──┬──[4.7kΩ]──> 3.3V_LOGIC             [GPIO 19] ──[4.7kΩ]──> (B) C1815 #1 (E->GND)

                     ├──> OLED (SDA)                                             └──(C)──┬──[10kΩ]──> 6V_MOTOR

                     └──> DS3231 (SDA)                                                   └──> (G) IRF9540N

   [GPIO 22 (SCL)] ──┬──[4.7kΩ]──> 3.3V_LOGIC               (6V_MOTOR) ──> (S) IRF9540N (D) ──> [VM TB6612]

                     ├──> OLED (SCL)                      [GPIO 13] ──> TB6612 (AIN1)

                     └──> DS3231 (SCL)                    [GPIO 14] ──> TB6612 (AIN2)

                                                          [GPIO 18] ──> TB6612 (PWMA)

   --- BÀN PHÍM & NÚT SETUP (KHỐI 4) ---                  [GPIO 27] ──> TB6612 (STBY)

   [GPIO 25] ──> TTP229 (SCL)                             (3.3V_LOGIC) ──> TB6612 (VCC) | [AO1, AO2] <==> [N20]

   [GPIO 26] ──> TTP229 (SDO)

   [GPIO 36] ──┬──[10kΩ]──> 3.3V_LOGIC                    --- TEST CỬA & BÁO HIỆU (KHỐI 6) ---

               └──[Nút Setup]──> GND                      [GPIO 35] ──┬──[10kΩ]──> 3.3V_LOGIC

                                                                      └──[Jumper Test]──> GND *(Cắm=Đóng)*

                                                          [GPIO 23] ──[4.7kΩ]──> (B) C1815 #2 (E->GND)

                                                                                 └──(C)──> (-) Còi 5V (+)──> 6V_MOTOR

                                                          [GPIO 16] ──> (+) LED Xanh (-) ──[220Ω..330Ω]──> GND

                                                          [GPIO 17] ──> (+) LED Đỏ   (-) ──[220Ω..330Ω]──> GND

====================================================================================================
