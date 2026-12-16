idf_component_register(
    SRCS
        "src/hal_init.c"
        "src/hal_i2c.c"
        "src/hal_oled.c"
        "src/hal_rtc_ds3231.c"
        "src/hal_keypad_ttp229.c"
        "src/hal_lock_tb6612.c"
        "src/hal_io.c"
        "src/hal_sleep.c"
    INCLUDE_DIRS "include"
    PRIV_INCLUDE_DIRS "src"
    REQUIRES driver esp_adc esp_timer esp_hw_support esp_rom freertos log
)
