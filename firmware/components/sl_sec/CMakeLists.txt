idf_component_register(
    SRCS
        "src/sl_crypto.c"
        "src/sl_storage_nvs.c"
        "src/sl_offline_pin.c"
        "src/sl_ble_proto.c"
        "src/sl_ble_gatt.c"
    INCLUDE_DIRS "include"
    REQUIRES mbedtls nvs_flash bt esp_hw_support esp_common esp_timer
)
