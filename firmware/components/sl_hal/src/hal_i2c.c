/**
 * @file hal_i2c.c
 * @brief Shared ESP-IDF v5.x I2C master bus and static FreeRTOS mutex guard.
 */

#include "hal_internal.h"
#include "sl_board_pins.h"
#include "esp_log.h"
#include "freertos/FreeRTOS.h"
#include "freertos/semphr.h"

static const char *TAG = "SL_HAL_I2C";

static i2c_master_bus_handle_t s_i2c_bus = NULL;
static StaticSemaphore_t       s_i2c_mutex_buf;
static SemaphoreHandle_t       s_i2c_mutex = NULL;

esp_err_t hal_i2c_init(void)
{
    if (s_i2c_mutex == NULL) {
        s_i2c_mutex = xSemaphoreCreateMutexStatic(&s_i2c_mutex_buf);
        if (s_i2c_mutex == NULL) {
            return ESP_ERR_NO_MEM;
        }
    }

    if (s_i2c_bus != NULL) {
        return ESP_OK;
    }

    const i2c_master_bus_config_t bus_cfg = {
        .i2c_port                     = SL_I2C_PORT_NUM,
        .sda_io_num                   = SL_PIN_I2C_SDA,
        .scl_io_num                   = SL_PIN_I2C_SCL,
        .clk_source                   = I2C_CLK_SRC_DEFAULT,
        .glitch_ignore_cnt            = 7U,
        .intr_priority                = 0,
        .trans_queue_depth            = 0,
        .flags.enable_internal_pullup = true,
    };

    const esp_err_t err = i2c_new_master_bus(&bus_cfg, &s_i2c_bus);
    if (err != ESP_OK) {
        ESP_LOGE(TAG, "i2c_new_master_bus failed: %s", esp_err_to_name(err));
        s_i2c_bus = NULL;
        return err;
    }

    ESP_LOGI(TAG, "Shared I2C bus initialized (SDA=%d, SCL=%d, %lu Hz).",
             (int)SL_PIN_I2C_SDA, (int)SL_PIN_I2C_SCL, (unsigned long)SL_I2C_FREQ_HZ);
    return ESP_OK;
}

i2c_master_bus_handle_t hal_i2c_get_bus(void)
{
    return s_i2c_bus;
}

bool hal_i2c_lock(uint32_t timeout_ms)
{
    if (s_i2c_mutex == NULL) {
        return false;
    }
    return (xSemaphoreTake(s_i2c_mutex, pdMS_TO_TICKS(timeout_ms)) == pdTRUE);
}

void hal_i2c_unlock(void)
{
    if (s_i2c_mutex != NULL) {
        (void)xSemaphoreGive(s_i2c_mutex);
    }
}
