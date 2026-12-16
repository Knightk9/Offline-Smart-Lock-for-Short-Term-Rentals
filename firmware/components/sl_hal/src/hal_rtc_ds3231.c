/**
 * @file hal_rtc_ds3231.c
 * @brief DS3231 I2C RTC driver on shared `driver/i2c_master.h` bus (no `<time.h>`).
 *
 * @note Detects I2C errors (`ESP_FAIL`) and Oscillator Stop Flag (`OSF`, reg 0x0F bit 7
 *       -> `ESP_ERR_INVALID_STATE`) to enforce 3-step `RTC_TAMPER` protection.
 */

#include "hal_internal.h"
#include "sl_board_pins.h"
#include "sl_hal.h"
#include "esp_log.h"

static const char *TAG = "SL_HAL_RTC";

#define DS3231_REG_TIME_START   0x00U
#define DS3231_REG_STATUS       0x0FU
#define DS3231_STATUS_OSF_BIT   0x80U
#define UNIX_EPOCH_2000_01_01   946684800U
#define SECONDS_PER_DAY         86400U
#define SECONDS_PER_HOUR        3600U
#define SECONDS_PER_MIN         60U

static i2c_master_dev_handle_t s_rtc_dev    = NULL;
static bool                    s_rtc_online = false;

static uint8_t bcd_to_bin(uint8_t bcd)
{
    return (uint8_t)(((bcd >> 4U) * 10U) + (bcd & 0x0FU));
}

static uint8_t bin_to_bcd(uint8_t bin)
{
    return (uint8_t)(((bin / 10U) << 4U) | (bin % 10U));
}

static bool is_valid_bcd_byte(uint8_t bcd)
{
    return ((bcd >> 4U) <= 9U) && ((bcd & 0x0FU) <= 9U);
}

static bool is_leap_year(uint32_t full_year)
{
    return (((full_year % 4U) == 0U) && ((full_year % 100U) != 0U)) ||
           ((full_year % 400U) == 0U);
}

static uint8_t days_in_month(uint32_t full_year, uint32_t month_1_12)
{
    static const uint8_t k_dim[12] = {31U, 28U, 31U, 30U, 31U, 30U, 31U, 31U, 30U, 31U, 30U, 31U};
    if ((month_1_12 < 1U) || (month_1_12 > 12U)) {
        return 0U;
    }
    if ((month_1_12 == 2U) && is_leap_year(full_year)) {
        return 29U;
    }
    return k_dim[month_1_12 - 1U];
}

static esp_err_t rtc_read_regs(uint8_t start_reg, uint8_t *out_buf, size_t len)
{
    if ((s_rtc_dev == NULL) || (out_buf == NULL) || (len == 0U)) {
        return ESP_ERR_INVALID_ARG;
    }
    return i2c_master_transmit_receive(s_rtc_dev, &start_reg, 1U, out_buf, len, SL_I2C_TIMEOUT_MS);
}

static esp_err_t rtc_write_regs(uint8_t start_reg, const uint8_t *data, size_t len)
{
    uint8_t tx[16];
    if ((s_rtc_dev == NULL) || (data == NULL) || (len == 0U) || (len >= sizeof(tx))) {
        return ESP_ERR_INVALID_ARG;
    }
    tx[0] = start_reg;
    for (size_t i = 0U; i < len; ++i) {
        tx[1U + i] = data[i];
    }
    return i2c_master_transmit(s_rtc_dev, tx, len + 1U, SL_I2C_TIMEOUT_MS);
}

esp_err_t hal_rtc_init(void)
{
    i2c_master_bus_handle_t bus = hal_i2c_get_bus();
    if (bus == NULL) {
        return ESP_ERR_INVALID_STATE;
    }

    if (!hal_i2c_lock(200U)) {
        return ESP_ERR_TIMEOUT;
    }

    esp_err_t err = i2c_master_probe(bus, SL_I2C_ADDR_DS3231, SL_I2C_TIMEOUT_MS);
    if (err != ESP_OK) {
        hal_i2c_unlock();
        s_rtc_online = false;
        ESP_LOGW(TAG, "DS3231 not detected at 0x%02X (%s); RTC will report tamper.",
                 (unsigned)SL_I2C_ADDR_DS3231, esp_err_to_name(err));
        return err;
    }

    if (s_rtc_dev == NULL) {
        const i2c_device_config_t dev_cfg = {
            .dev_addr_length = I2C_ADDR_BIT_LEN_7,
            .device_address  = SL_I2C_ADDR_DS3231,
            .scl_speed_hz    = SL_I2C_FREQ_HZ,
        };
        err = i2c_master_bus_add_device(bus, &dev_cfg, &s_rtc_dev);
        if (err != ESP_OK) {
            hal_i2c_unlock();
            s_rtc_online = false;
            ESP_LOGE(TAG, "i2c_master_bus_add_device failed: %s", esp_err_to_name(err));
            return err;
        }
    }

    hal_i2c_unlock();
    s_rtc_online = true;

    uint32_t now_utc = 0U;
    err = sl_hal_rtc_get_utc(&now_utc);
    if (err == ESP_ERR_INVALID_STATE) {
        ESP_LOGW(TAG, "DS3231 detected at 0x68 with OSF=1 (clock needs sync).");
    } else if (err == ESP_OK) {
        ESP_LOGI(TAG, "DS3231 ready at 0x68, UTC=%lu.", (unsigned long)now_utc);
    } else {
        ESP_LOGW(TAG, "DS3231 read returned %s.", esp_err_to_name(err));
    }
    return ESP_OK;
}

esp_err_t sl_hal_rtc_get_utc(uint32_t *out_utc)
{
    uint8_t regs[7];
    uint8_t status_reg = 0U;

    if (out_utc == NULL) {
        return ESP_ERR_INVALID_ARG;
    }
    if ((!s_rtc_online) || (s_rtc_dev == NULL)) {
        return ESP_FAIL;
    }
    if (!hal_i2c_lock(100U)) {
        return ESP_FAIL;
    }

    esp_err_t err = rtc_read_regs(DS3231_REG_TIME_START, regs, sizeof(regs));
    if (err == ESP_OK) {
        err = rtc_read_regs(DS3231_REG_STATUS, &status_reg, 1U);
    }
    hal_i2c_unlock();

    if (err != ESP_OK) {
        return ESP_FAIL;
    }
    if ((status_reg & DS3231_STATUS_OSF_BIT) != 0U) {
        return ESP_ERR_INVALID_STATE;
    }

    const uint8_t sec_bcd  = (uint8_t)(regs[0] & 0x7FU);
    const uint8_t min_bcd  = (uint8_t)(regs[1] & 0x7FU);
    const uint8_t date_bcd = (uint8_t)(regs[4] & 0x3FU);
    const uint8_t mon_bcd  = (uint8_t)(regs[5] & 0x1FU);
    const uint8_t yr_bcd   = regs[6];

    if ((!is_valid_bcd_byte(sec_bcd)) || (!is_valid_bcd_byte(min_bcd)) ||
        (!is_valid_bcd_byte(date_bcd)) || (!is_valid_bcd_byte(mon_bcd)) ||
        (!is_valid_bcd_byte(yr_bcd))) {
        return ESP_FAIL;
    }

    uint32_t hour = 0U;
    if ((regs[2] & 0x40U) != 0U) {
        /* 12-hour format */
        const uint8_t hr12_bcd = (uint8_t)(regs[2] & 0x1FU);
        if (!is_valid_bcd_byte(hr12_bcd)) {
            return ESP_FAIL;
        }
        uint32_t hr12 = bcd_to_bin(hr12_bcd);
        if ((hr12 < 1U) || (hr12 > 12U)) {
            return ESP_FAIL;
        }
        const bool is_pm = ((regs[2] & 0x20U) != 0U);
        if (hr12 == 12U) {
            hour = is_pm ? 12U : 0U;
        } else {
            hour = is_pm ? (hr12 + 12U) : hr12;
        }
    } else {
        /* 24-hour format */
        const uint8_t hr24_bcd = (uint8_t)(regs[2] & 0x3FU);
        if (!is_valid_bcd_byte(hr24_bcd)) {
            return ESP_FAIL;
        }
        hour = bcd_to_bin(hr24_bcd);
    }

    const uint32_t sec   = bcd_to_bin(sec_bcd);
    const uint32_t min   = bcd_to_bin(min_bcd);
    const uint32_t mday  = bcd_to_bin(date_bcd);
    const uint32_t month = bcd_to_bin(mon_bcd);
    const uint32_t yr_2k = bcd_to_bin(yr_bcd);
    const uint32_t year  = 2000U + yr_2k;

    if ((sec > 59U) || (min > 59U) || (hour > 23U) || (month < 1U) || (month > 12U)) {
        return ESP_FAIL;
    }
    const uint8_t max_mday = days_in_month(year, month);
    if ((mday < 1U) || (mday > (uint32_t)max_mday)) {
        return ESP_FAIL;
    }

    uint32_t days = 0U;
    for (uint32_t y = 2000U; y < year; ++y) {
        days += is_leap_year(y) ? 366U : 365U;
    }
    for (uint32_t m = 1U; m < month; ++m) {
        days += (uint32_t)days_in_month(year, m);
    }
    days += (mday - 1U);

    *out_utc = UNIX_EPOCH_2000_01_01 + (days * SECONDS_PER_DAY) +
               (hour * SECONDS_PER_HOUR) + (min * SECONDS_PER_MIN) + sec;
    return ESP_OK;
}

esp_err_t sl_hal_rtc_set_utc(uint32_t new_utc)
{
    if ((!s_rtc_online) || (s_rtc_dev == NULL) || (new_utc < UNIX_EPOCH_2000_01_01)) {
        return ESP_ERR_INVALID_ARG;
    }

    uint32_t rem_sec  = new_utc - UNIX_EPOCH_2000_01_01;
    uint32_t days     = rem_sec / SECONDS_PER_DAY;
    uint32_t day_sec  = rem_sec % SECONDS_PER_DAY;
    const uint32_t hour = day_sec / SECONDS_PER_HOUR;
    day_sec            %= SECONDS_PER_HOUR;
    const uint32_t min  = day_sec / SECONDS_PER_MIN;
    const uint32_t sec  = day_sec % SECONDS_PER_MIN;

    /* 2000-01-01 was Saturday (6 in 0=Sun..6=Sat); DS3231 uses 1..7 */
    const uint32_t dow = ((days + 6U) % 7U) + 1U;

    uint32_t year = 2000U;
    while (year <= 2099U) {
        const uint32_t yd = is_leap_year(year) ? 366U : 365U;
        if (days < yd) {
            break;
        }
        days -= yd;
        ++year;
    }
    if (year > 2099U) {
        return ESP_ERR_INVALID_ARG;
    }

    uint32_t month = 1U;
    while (month <= 12U) {
        const uint32_t md = (uint32_t)days_in_month(year, month);
        if (days < md) {
            break;
        }
        days -= md;
        ++month;
    }
    const uint32_t mday = days + 1U;

    const uint8_t regs[7] = {
        bin_to_bcd((uint8_t)sec),
        bin_to_bcd((uint8_t)min),
        bin_to_bcd((uint8_t)hour), /* bit 6 = 0 => 24-hour mode */
        (uint8_t)dow,
        bin_to_bcd((uint8_t)mday),
        bin_to_bcd((uint8_t)month),
        bin_to_bcd((uint8_t)(year - 2000U))
    };

    if (!hal_i2c_lock(100U)) {
        return ESP_ERR_TIMEOUT;
    }

    esp_err_t err = rtc_write_regs(DS3231_REG_TIME_START, regs, sizeof(regs));
    if (err == ESP_OK) {
        uint8_t status_reg = 0U;
        err = rtc_read_regs(DS3231_REG_STATUS, &status_reg, 1U);
        if (err == ESP_OK) {
            status_reg = (uint8_t)(status_reg & (uint8_t)(~DS3231_STATUS_OSF_BIT));
            err = rtc_write_regs(DS3231_REG_STATUS, &status_reg, 1U);
        }
    }
    hal_i2c_unlock();

    if (err == ESP_OK) {
        ESP_LOGI(TAG, "DS3231 synchronized to UTC=%lu (OSF cleared).", (unsigned long)new_utc);
    }
    return err;
}

bool sl_hal_rtc_is_healthy(void)
{
    uint32_t dummy_utc = 0U;
    return (sl_hal_rtc_get_utc(&dummy_utc) == ESP_OK);
}
