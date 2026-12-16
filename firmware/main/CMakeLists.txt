string(TIMESTAMP SL_BUILD_EPOCH_UTC "%s" UTC)
if(NOT SL_BUILD_EPOCH_UTC MATCHES "^[0-9]+$")
    set(SL_BUILD_EPOCH_UTC "1797379200")
endif()

idf_component_register(
    SRCS
        "main.c"
        "lock_fsm.c"
        "app_ble_bridge.c"
        "hal_selftest.c"
    INCLUDE_DIRS "."
    REQUIRES sl_sec sl_hal mbedtls esp_timer esp_hw_support log freertos
)

target_compile_definitions(${COMPONENT_LIB} PRIVATE SL_BUILD_EPOCH_UTC=${SL_BUILD_EPOCH_UTC}U)
