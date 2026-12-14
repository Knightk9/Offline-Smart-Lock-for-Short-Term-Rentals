/**
 * @file sl_ble_gatt.c
 * @brief ESP32 NimBLE GATT Server and Security Manager wrapper (`ENC_MITM`, LE SC, Max Bonds = 1).
 *
 * @note Bridges NimBLE GAP/SMP/GATT events (`RX_CMD`, `TX_RESP`, MTU updates,
 *       6-digit OLED Passkey display, 15s idle disconnect, deferred unpair bond wipe)
 *       directly into the portable `sl_ble_proto` state machine.
 */

#include "sl_ble_gatt.h"
#include "esp_log.h"
#include "esp_timer.h"
#include "freertos/FreeRTOS.h"
#include "freertos/task.h"
#include "host/ble_att.h"
#include "host/ble_hs.h"
#include "host/ble_uuid.h"
#include "host/util/util.h"
#include "mbedtls/platform_util.h"
#include "nimble/nimble_port.h"
#include "nimble/nimble_port_freertos.h"
#include "services/gap/ble_svc_gap.h"
#include "services/gatt/ble_svc_gatt.h"
#include "sl_crypto.h"
#include <string.h>

/** @brief ESP-IDF NimBLE NVS bond storage initializer (defined in nimble_port). */
extern void ble_store_config_init(void);

/** @brief Log tag for NimBLE GATT/SMP diagnostics. */
#define SL_GATT_TAG "SL_BLE_GATT"

/** @brief Target ATT MTU requested/advertised to peer (target >= 185B). */
#define SL_GATT_PREFERRED_MTU 247U

/** @brief Threshold below which 2-byte Fallback Chunking pacing applies. */
#define SL_GATT_NO_CHUNK_MTU 185U

/** @brief Inter-chunk Notify pacing interval in milliseconds (Fallback Chunking). */
#define SL_GATT_CHUNK_PACING_MS 20U

/** @brief Idle BLE disconnect timeout in microseconds (15 seconds). */
#define SL_GATT_IDLE_TIMEOUT_US 15000000ULL

/** @brief Deferred disconnect delay after RESP_OK / RESP_ERR(0x08) Notify (200 ms). */
#define SL_GATT_DEFERRED_DISC_US 200000ULL

/** @brief Setup advertising duration in milliseconds (120 seconds). */
#define SL_GATT_ADV_SETUP_DURATION_MS 120000

/** @brief Normal advertising duration in milliseconds (30 seconds). */
#define SL_GATT_ADV_NORMAL_DURATION_MS 30000

/** @brief Setup advertising interval in 0.625ms units (160 * 0.625ms = 100ms). */
#define SL_GATT_ADV_SETUP_ITVL 160U

/** @brief Normal advertising interval in 0.625ms units (80 * 0.625ms = 50ms). */
#define SL_GATT_ADV_NORMAL_ITVL 80U

/** @brief Preferred BLE connection interval minimum (12 * 1.25ms = 15ms). */
#define SL_GATT_CONN_ITVL_MIN 12U

/** @brief Preferred BLE connection interval maximum (24 * 1.25ms = 30ms). */
#define SL_GATT_CONN_ITVL_MAX 24U

/** @brief Preferred BLE supervision timeout (400 * 10ms = 4000ms). */
#define SL_GATT_CONN_SUP_TIMEOUT 400U

/** @brief Decimal modulus for 6-digit OLED pairing Passkey `[0..999999]`. */
#define SL_GATT_PASSKEY_MOD 1000000U

/** @brief Rejection-sampling ceiling (`floor(2^32 / 10^6) * 10^6`) to avoid modulo bias. */
#define SL_GATT_PASSKEY_LIMIT 4294000000U

/** @brief Fallback local GAP name when caller omits `device_name`. */
#define SL_GATT_DEFAULT_NAME "SLOCK-0000"

/** @brief Maximum static local GAP name buffer length including NUL. */
#define SL_GATT_NAME_MAX_LEN 32U

/**
 * @brief SmartLock Control Primary Service UUID: `7A100001-4E2B-4C8F-9A3D-8F1C2B3D4E5F`.
 * @note Stored in NimBLE little-endian 128-bit UUID byte order.
 */
static const ble_uuid128_t s_svc_uuid = BLE_UUID128_INIT(
    0x5FU, 0x4EU, 0x3DU, 0x2BU, 0x1CU, 0x8FU, 0x3DU, 0x9AU,
    0x8FU, 0x4CU, 0x2BU, 0x4EU, 0x01U, 0x00U, 0x10U, 0x7AU
);

/**
 * @brief RX_CMD Characteristic UUID: `7A100002-4E2B-4C8F-9A3D-8F1C2B3D4E5F`.
 */
static const ble_uuid128_t s_rx_cmd_uuid = BLE_UUID128_INIT(
    0x5FU, 0x4EU, 0x3DU, 0x2BU, 0x1CU, 0x8FU, 0x3DU, 0x9AU,
    0x8FU, 0x4CU, 0x2BU, 0x4EU, 0x02U, 0x00U, 0x10U, 0x7AU
);

/**
 * @brief TX_RESP Characteristic UUID: `7A100003-4E2B-4C8F-9A3D-8F1C2B3D4E5F`.
 */
static const ble_uuid128_t s_tx_resp_uuid = BLE_UUID128_INIT(
    0x5FU, 0x4EU, 0x3DU, 0x2BU, 0x1CU, 0x8FU, 0x3DU, 0x9AU,
    0x8FU, 0x4CU, 0x2BU, 0x4EU, 0x03U, 0x00U, 0x10U, 0x7AU
);

/**
 * @brief Static state for the ESP32 NimBLE GATT Server and Security Manager wrapper.
 */
typedef struct {
    sl_ble_gatt_config_t   cfg;
    char                   device_name[SL_GATT_NAME_MAX_LEN];
    uint16_t               conn_handle;
    uint16_t               tx_resp_val_handle;
    uint8_t                own_addr_type;
    sl_ble_gatt_adv_mode_t adv_mode;
    bool                   initialized;
    bool                   host_synced;
    bool                   adv_pending;
    bool                   notify_enabled;
    bool                   clear_bonds_on_disconnect;
    esp_timer_handle_t     idle_timer;
    esp_timer_handle_t     unpair_timer;
} sl_gatt_state_t;

static sl_gatt_state_t s_gatt = {
    .conn_handle               = BLE_HS_CONN_HANDLE_NONE,
    .tx_resp_val_handle        = 0U,
    .own_addr_type             = BLE_OWN_ADDR_PUBLIC,
    .adv_mode                  = SL_BLE_ADV_MODE_NORMAL,
    .initialized               = false,
    .host_synced               = false,
    .adv_pending               = false,
    .notify_enabled            = false,
    .clear_bonds_on_disconnect = false,
    .idle_timer                = NULL,
    .unpair_timer              = NULL
};

/** @brief Static flat RX buffer for GATT characteristic write copies (MISRA static allocation). */
static uint8_t s_rx_flat_buf[SL_BLE_MAX_FRAME_SIZE];

/* Forward declarations for NimBLE callbacks */
static int sl_gatt_gap_event(struct ble_gap_event *event, void *arg);
static int sl_gatt_chr_access(uint16_t conn_handle,
                              uint16_t attr_handle,
                              struct ble_gatt_access_ctxt *ctxt,
                              void *arg);

/**
 * @brief SmartLock Control Service characteristic table (`RX_CMD` and `TX_RESP`).
 */
static const struct ble_gatt_chr_def s_gatt_chrs[] = {
    {
        .uuid       = &s_rx_cmd_uuid.u,
        .access_cb  = sl_gatt_chr_access,
        .arg        = NULL,
        .descriptors = NULL,
        .flags      = BLE_GATT_CHR_F_WRITE |
                      BLE_GATT_CHR_F_WRITE_ENC |
                      BLE_GATT_CHR_F_WRITE_AUTHEN,
        .min_key_size = 16U,
        .val_handle = NULL,
    },
    {
        .uuid       = &s_tx_resp_uuid.u,
        .access_cb  = sl_gatt_chr_access,
        .arg        = NULL,
        .descriptors = NULL,
        .flags      = BLE_GATT_CHR_F_NOTIFY |
                      BLE_GATT_CHR_F_NOTIFY_INDICATE_ENC |
                      BLE_GATT_CHR_F_NOTIFY_INDICATE_AUTHEN,
        .min_key_size = 16U,
        .val_handle = &s_gatt.tx_resp_val_handle,
    },
    {
        0
    }
};

/**
 * @brief Primary GATT service registry table (`SmartLock Control Service`).
 */
static const struct ble_gatt_svc_def s_gatt_svcs[] = {
    {
        .type            = BLE_GATT_SVC_TYPE_PRIMARY,
        .uuid            = &s_svc_uuid.u,
        .includes        = NULL,
        .characteristics = s_gatt_chrs,
    },
    {
        0
    }
};

/**
 * @brief Restart the 15-second inactivity disconnect timer on an active connection.
 */
static void sl_gatt_reset_idle_timer(void)
{
    if (s_gatt.idle_timer != NULL) {
        (void)esp_timer_stop(s_gatt.idle_timer);
        (void)esp_timer_start_once(s_gatt.idle_timer, SL_GATT_IDLE_TIMEOUT_US);
    }
}

/**
 * @brief Timer callback triggered after 15s of BLE inactivity to close the link.
 *
 * @param[in] arg  Unused timer context pointer.
 */
static void sl_gatt_idle_timer_cb(void *arg)
{
    (void)arg;
    if (s_gatt.conn_handle != BLE_HS_CONN_HANDLE_NONE) {
        ESP_LOGI(SL_GATT_TAG, "Idle timeout reached (15s); terminating BLE link.");
        (void)ble_gap_terminate(s_gatt.conn_handle, BLE_ERR_REM_USER_CONN_TERM);
    }
}

/**
 * @brief Timer callback triggered ~200 ms after Notify queuing to disconnect cleanly.
 *
 * Used for `CMD_UNPAIR` (`RESP_OK` Notify followed by disconnect + `ble_store_clear()`)
 * and `ERR_RATE_LIMITED` (`RESP_ERR(0x08)` Notify followed by disconnect).
 *
 * @param[in] arg  Unused timer context pointer.
 */
static void sl_gatt_unpair_timer_cb(void *arg)
{
    (void)arg;
    if (s_gatt.conn_handle != BLE_HS_CONN_HANDLE_NONE) {
        (void)ble_gap_terminate(s_gatt.conn_handle, BLE_ERR_REM_USER_CONN_TERM);
    } else {
        if (s_gatt.clear_bonds_on_disconnect) {
            s_gatt.clear_bonds_on_disconnect = false;
            (void)ble_store_clear();
        }
    }
}

/**
 * @brief Generate a uniform 6-digit pairing passkey `[0..999999]` using HW TRNG.
 *
 * @param[out] out_passkey  Generated numeric Passkey.
 *
 * @return `SL_OK` on success; `SL_ERR_CRYPTO_FAIL` on RNG failure.
 */
static sl_status_t sl_gatt_generate_passkey(uint32_t *out_passkey)
{
    uint8_t     raw[4]  = { 0U, 0U, 0U, 0U };
    sl_status_t status  = SL_ERR_CRYPTO_FAIL;
    uint32_t    val     = 0U;
    uint32_t    attempt = 0U;

    if (out_passkey == NULL) {
        return SL_ERR_INVALID_ARG;
    }

    for (attempt = 0U; attempt < 16U; ++attempt) {
        status = sl_crypto_random_bytes(raw, sizeof(raw));
        if (status != SL_OK) {
            mbedtls_platform_zeroize(raw, sizeof(raw));
            return status;
        }
        val = ((uint32_t)raw[0] << 24U) |
              ((uint32_t)raw[1] << 16U) |
              ((uint32_t)raw[2] << 8U) |
              (uint32_t)raw[3];
        if (val < SL_GATT_PASSKEY_LIMIT) {
            *out_passkey = val % SL_GATT_PASSKEY_MOD;
            mbedtls_platform_zeroize(raw, sizeof(raw));
            return SL_OK;
        }
    }

    *out_passkey = val % SL_GATT_PASSKEY_MOD;
    mbedtls_platform_zeroize(raw, sizeof(raw));
    return SL_OK;
}

/**
 * @brief Configure GAP ADV_IND + Scan Response payloads and start advertising.
 *
 * @param[in] mode  Target advertising policy mode (`SETUP` or `NORMAL`).
 *
 * @return `SL_OK` on success; `SL_ERR_CRYPTO_FAIL` if NimBLE rejects fields/start.
 */
static sl_status_t sl_gatt_configure_and_start_adv(sl_ble_gatt_adv_mode_t mode)
{
    struct ble_hs_adv_fields  fields;
    struct ble_hs_adv_fields  rsp_fields;
    struct ble_gap_adv_params adv_params;
    uint8_t                   mfg_data[3] = { 0xFFU, 0xFFU, (uint8_t)mode };
    size_t                    name_len    = strlen(s_gatt.device_name);
    int32_t                   duration_ms = SL_GATT_ADV_NORMAL_DURATION_MS;
    int                       rc          = 0;

    if (ble_gap_adv_active() != 0) {
        (void)ble_gap_adv_stop();
    }

    (void)memset(&fields, 0, sizeof(fields));
    fields.flags                = BLE_HS_ADV_F_DISC_GEN | BLE_HS_ADV_F_BREDR_UNSUP;
    fields.uuids128             = &s_svc_uuid;
    fields.num_uuids128         = 1U;
    fields.uuids128_is_complete = 1U;
    fields.mfg_data             = mfg_data;
    fields.mfg_data_len         = (uint8_t)sizeof(mfg_data);

    rc = ble_gap_adv_set_fields(&fields);
    if (rc != 0) {
        ESP_LOGE(SL_GATT_TAG, "ble_gap_adv_set_fields failed: rc=%d", rc);
        return SL_ERR_CRYPTO_FAIL;
    }

    (void)memset(&rsp_fields, 0, sizeof(rsp_fields));
    if (name_len > 29U) {
        name_len = 29U;
    }
    rsp_fields.name             = (const uint8_t *)s_gatt.device_name;
    rsp_fields.name_len         = (uint8_t)name_len;
    rsp_fields.name_is_complete = 1U;

    rc = ble_gap_adv_rsp_set_fields(&rsp_fields);
    if (rc != 0) {
        ESP_LOGE(SL_GATT_TAG, "ble_gap_adv_rsp_set_fields failed: rc=%d", rc);
        return SL_ERR_CRYPTO_FAIL;
    }

    (void)memset(&adv_params, 0, sizeof(adv_params));
    adv_params.conn_mode = BLE_GAP_CONN_MODE_UND;
    adv_params.disc_mode = BLE_GAP_DISC_MODE_GEN;

    if (mode == SL_BLE_ADV_MODE_SETUP) {
        adv_params.itvl_min = SL_GATT_ADV_SETUP_ITVL;
        adv_params.itvl_max = SL_GATT_ADV_SETUP_ITVL;
        duration_ms         = SL_GATT_ADV_SETUP_DURATION_MS;
    } else {
        adv_params.itvl_min = SL_GATT_ADV_NORMAL_ITVL;
        adv_params.itvl_max = SL_GATT_ADV_NORMAL_ITVL;
        duration_ms         = SL_GATT_ADV_NORMAL_DURATION_MS;
    }

    rc = ble_gap_adv_start(s_gatt.own_addr_type,
                           NULL,
                           duration_ms,
                           &adv_params,
                           sl_gatt_gap_event,
                           NULL);
    if (rc != 0) {
        ESP_LOGE(SL_GATT_TAG, "ble_gap_adv_start failed: rc=%d", rc);
        return SL_ERR_CRYPTO_FAIL;
    }

    s_gatt.adv_pending = false;
    return SL_OK;
}

/**
 * @brief Request low-latency BLE connection parameters (15..30 ms, slave latency 0).
 *
 * @param[in] conn_handle  Active GAP connection handle.
 */
static void sl_gatt_request_conn_params(uint16_t conn_handle)
{
    struct ble_gap_upd_params params;

    (void)memset(&params, 0, sizeof(params));
    params.itvl_min            = SL_GATT_CONN_ITVL_MIN;
    params.itvl_max            = SL_GATT_CONN_ITVL_MAX;
    params.latency             = 0U;
    params.supervision_timeout = SL_GATT_CONN_SUP_TIMEOUT;

    (void)ble_gap_update_params(conn_handle, &params);
}

/**
 * @brief Handle `BLE_GAP_EVENT_PASSKEY_ACTION` under strict Setup vs Normal policy.
 *
 * @param[in] event  NimBLE passkey action GAP event.
 */
static void sl_gatt_handle_passkey_action(const struct ble_gap_event *event)
{
    struct ble_sm_io pkey;
    uint32_t         passkey = 0U;
    int              rc      = 0;

    if (event->passkey.params.action != BLE_SM_IOACT_DISP) {
        return;
    }

    /* New pairing / passkey display is strictly allowed only in physical Setup Mode */
    if (s_gatt.adv_mode != SL_BLE_ADV_MODE_SETUP) {
        ESP_LOGW(SL_GATT_TAG, "Rejecting pairing attempt outside Setup Mode.");
        (void)ble_gap_terminate(event->passkey.conn_handle, BLE_ERR_AUTH_FAIL);
        return;
    }

    if (sl_gatt_generate_passkey(&passkey) != SL_OK) {
        (void)ble_gap_terminate(event->passkey.conn_handle, BLE_ERR_AUTH_FAIL);
        return;
    }

    if (s_gatt.cfg.on_passkey_display != NULL) {
        s_gatt.cfg.on_passkey_display(passkey, s_gatt.cfg.passkey_user_ctx);
    }

    (void)memset(&pkey, 0, sizeof(pkey));
    pkey.action  = BLE_SM_IOACT_DISP;
    pkey.passkey = passkey;
    rc           = ble_sm_inject_io(event->passkey.conn_handle, &pkey);
    mbedtls_platform_zeroize(&pkey, sizeof(pkey));

    if (rc != 0) {
        ESP_LOGE(SL_GATT_TAG, "ble_sm_inject_io failed: rc=%d", rc);
        (void)ble_gap_terminate(event->passkey.conn_handle, BLE_ERR_AUTH_FAIL);
    }
}

/**
 * @brief NimBLE GAP & Security Manager event handler.
 *
 * @param[in] event  GAP event payload provided by NimBLE host.
 * @param[in] arg    Unused callback argument.
 *
 * @return 0 on handled events, or repeat-pairing policy constant.
 */
static int sl_gatt_gap_event(struct ble_gap_event *event, void *arg)
{
    struct ble_gap_conn_desc desc;
    int                      rc = 0;

    (void)arg;
    if (event == NULL) {
        return 0;
    }

    switch (event->type) {
    case BLE_GAP_EVENT_CONNECT:
        if (event->connect.status == 0) {
            s_gatt.conn_handle    = event->connect.conn_handle;
            s_gatt.notify_enabled = false;
            sl_ble_on_connect(s_gatt.cfg.proto_ctx, 23U);
            sl_gatt_request_conn_params(s_gatt.conn_handle);
            sl_gatt_reset_idle_timer();
        } else {
            s_gatt.conn_handle    = BLE_HS_CONN_HANDLE_NONE;
            s_gatt.notify_enabled = false;
        }
        break;

    case BLE_GAP_EVENT_DISCONNECT:
        if (s_gatt.idle_timer != NULL) {
            (void)esp_timer_stop(s_gatt.idle_timer);
        }
        if (s_gatt.unpair_timer != NULL) {
            (void)esp_timer_stop(s_gatt.unpair_timer);
        }
        s_gatt.conn_handle    = BLE_HS_CONN_HANDLE_NONE;
        s_gatt.notify_enabled = false;
        sl_ble_on_disconnect(s_gatt.cfg.proto_ctx);
        if (s_gatt.clear_bonds_on_disconnect) {
            s_gatt.clear_bonds_on_disconnect = false;
            (void)ble_store_clear();
        }
        break;

    case BLE_GAP_EVENT_MTU:
        sl_ble_on_mtu_changed(s_gatt.cfg.proto_ctx, event->mtu.value);
        break;

    case BLE_GAP_EVENT_SUBSCRIBE:
        if (event->subscribe.attr_handle == s_gatt.tx_resp_val_handle) {
            s_gatt.notify_enabled = (event->subscribe.cur_notify != 0U);
            sl_gatt_reset_idle_timer();
        }
        break;

    case BLE_GAP_EVENT_ENC_CHANGE:
        if (event->enc_change.status != 0) {
            ESP_LOGW(SL_GATT_TAG, "Encryption failed: status=%d", event->enc_change.status);
            (void)ble_gap_terminate(event->enc_change.conn_handle, BLE_ERR_AUTH_FAIL);
            break;
        }
        rc = ble_gap_conn_find(event->enc_change.conn_handle, &desc);
        if ((rc != 0) || (desc.sec_state.encrypted == 0U) || (desc.sec_state.authenticated == 0U)) {
            ESP_LOGW(SL_GATT_TAG, "Link lacks ENC+MITM; disconnecting.");
            (void)ble_gap_terminate(event->enc_change.conn_handle, BLE_ERR_AUTH_FAIL);
        }
        break;

    case BLE_GAP_EVENT_PASSKEY_ACTION:
        sl_gatt_handle_passkey_action(event);
        break;

    case BLE_GAP_EVENT_REPEAT_PAIRING:
        if (s_gatt.adv_mode == SL_BLE_ADV_MODE_SETUP) {
            rc = ble_gap_conn_find(event->repeat_pairing.conn_handle, &desc);
            if (rc == 0) {
                (void)ble_store_util_delete_peer(&desc.peer_id_addr);
            }
            return BLE_GAP_REPEAT_PAIRING_RETRY;
        }
        return BLE_GAP_REPEAT_PAIRING_IGNORE;

    case BLE_GAP_EVENT_ADV_COMPLETE:
        if (s_gatt.adv_pending) {
            (void)sl_gatt_configure_and_start_adv(s_gatt.adv_mode);
        }
        break;

    default:
        break;
    }

    return 0;
}

/**
 * @brief GATT Characteristic access callback enforcing `ENC_MITM` and routing `RX_CMD`.
 *
 * @param[in] conn_handle  Active GAP connection handle.
 * @param[in] attr_handle  Accessed GATT attribute handle.
 * @param[in] ctxt         NimBLE GATT access context.
 * @param[in] arg          Unused callback argument.
 *
 * @return `0` on success, or BLE ATT error code on invalid/unauthenticated access.
 */
static int sl_gatt_chr_access(uint16_t conn_handle,
                              uint16_t attr_handle,
                              struct ble_gatt_access_ctxt *ctxt,
                              void *arg)
{
    struct ble_gap_conn_desc desc;
    uint16_t                 om_len = 0U;
    uint16_t                 copied = 0U;
    sl_status_t              status = SL_OK;
    int                      rc     = 0;

    (void)attr_handle;
    (void)arg;

    if ((ctxt == NULL) || (ctxt->op != BLE_GATT_ACCESS_OP_WRITE_CHR)) {
        return BLE_ATT_ERR_UNLIKELY;
    }

    if (ble_uuid_cmp(ctxt->chr->uuid, &s_rx_cmd_uuid.u) != 0) {
        return BLE_ATT_ERR_ATTR_NOT_FOUND;
    }

    rc = ble_gap_conn_find(conn_handle, &desc);
    if ((rc != 0) || (desc.sec_state.encrypted == 0U) || (desc.sec_state.authenticated == 0U)) {
        return BLE_ATT_ERR_INSUFFICIENT_AUTHEN;
    }

    om_len = OS_MBUF_PKTLEN(ctxt->om);
    if ((om_len == 0U) || (om_len > (uint16_t)SL_BLE_MAX_FRAME_SIZE)) {
        return BLE_ATT_ERR_INVALID_ATTR_VALUE_LEN;
    }

    rc = ble_hs_mbuf_to_flat(ctxt->om, s_rx_flat_buf, (uint16_t)sizeof(s_rx_flat_buf), &copied);
    if ((rc != 0) || (copied == 0U)) {
        mbedtls_platform_zeroize(s_rx_flat_buf, sizeof(s_rx_flat_buf));
        return BLE_ATT_ERR_UNLIKELY;
    }

    sl_gatt_reset_idle_timer();
    status = sl_ble_on_rx_chunk(s_gatt.cfg.proto_ctx, s_rx_flat_buf, (size_t)copied);
    mbedtls_platform_zeroize(s_rx_flat_buf, sizeof(s_rx_flat_buf));

    /* Terminate link cleanly after RESP_ERR(ERR_RATE_LIMITED) Notify flushes */
    if ((status != SL_OK) &&
        (status != SL_ERR_CHUNK_INCOMPLETE) &&
        (s_gatt.cfg.proto_ctx != NULL) &&
        (s_gatt.cfg.proto_ctx->auth_fail_count >= 3U) &&
        (s_gatt.unpair_timer != NULL)) {
        (void)esp_timer_stop(s_gatt.unpair_timer);
        (void)esp_timer_start_once(s_gatt.unpair_timer, SL_GATT_DEFERRED_DISC_US);
    }

    return 0;
}

/**
 * @brief NimBLE host reset callback invoked on severe controller/host desync.
 *
 * @param[in] reason  NimBLE reset status code.
 */
static void sl_gatt_on_reset(int reason)
{
    s_gatt.host_synced = false;
    ESP_LOGE(SL_GATT_TAG, "NimBLE host reset: reason=%d", reason);
}

/**
 * @brief NimBLE host sync callback invoked when BLE controller & host synchronize.
 */
static void sl_gatt_on_sync(void)
{
    int rc = 0;

    rc = ble_hs_util_ensure_addr(0);
    if (rc != 0) {
        ESP_LOGE(SL_GATT_TAG, "ble_hs_util_ensure_addr failed: rc=%d", rc);
        return;
    }

    rc = ble_hs_id_infer_auto(0, &s_gatt.own_addr_type);
    if (rc != 0) {
        ESP_LOGE(SL_GATT_TAG, "ble_hs_id_infer_auto failed: rc=%d", rc);
        return;
    }

    s_gatt.host_synced = true;
    if (s_gatt.adv_pending) {
        (void)sl_gatt_configure_and_start_adv(s_gatt.adv_mode);
    }
}

/**
 * @brief Dedicated FreeRTOS task executing the NimBLE host event loop.
 *
 * @param[in] param  Unused FreeRTOS task argument.
 */
static void sl_gatt_host_task(void *param)
{
    (void)param;
    nimble_port_run();
    nimble_port_freertos_deinit();
}

sl_status_t sl_ble_gatt_init(const sl_ble_gatt_config_t *cfg)
{
    esp_err_t             err = ESP_OK;
    int                   rc  = 0;
    esp_timer_create_args_t timer_args;

    if ((cfg == NULL) || (cfg->proto_ctx == NULL)) {
        return SL_ERR_INVALID_ARG;
    }

    if (s_gatt.initialized) {
        s_gatt.cfg = *cfg;
        return SL_OK;
    }

    s_gatt.cfg                       = *cfg;
    s_gatt.conn_handle               = BLE_HS_CONN_HANDLE_NONE;
    s_gatt.host_synced               = false;
    s_gatt.adv_pending               = false;
    s_gatt.notify_enabled            = false;
    s_gatt.clear_bonds_on_disconnect = false;

    if ((cfg->device_name != NULL) && (cfg->device_name[0] != '\0')) {
        (void)strncpy(s_gatt.device_name, cfg->device_name, SL_GATT_NAME_MAX_LEN - 1U);
        s_gatt.device_name[SL_GATT_NAME_MAX_LEN - 1U] = '\0';
    } else {
        (void)strncpy(s_gatt.device_name, SL_GATT_DEFAULT_NAME, SL_GATT_NAME_MAX_LEN - 1U);
        s_gatt.device_name[SL_GATT_NAME_MAX_LEN - 1U] = '\0';
    }

    err = nimble_port_init();
    if (err != ESP_OK) {
        ESP_LOGE(SL_GATT_TAG, "nimble_port_init failed: %d", (int)err);
        return SL_ERR_CRYPTO_FAIL;
    }

    ble_hs_cfg.reset_cb        = sl_gatt_on_reset;
    ble_hs_cfg.sync_cb         = sl_gatt_on_sync;
    ble_hs_cfg.store_status_cb = ble_store_util_status_rr;

    /* Link-layer security: LE Secure Connections + MITM Passkey + Bonding (Max Bonds = 1) */
    ble_hs_cfg.sm_io_cap         = BLE_SM_IO_CAP_DISP_ONLY;
    ble_hs_cfg.sm_bonding        = 1U;
    ble_hs_cfg.sm_mitm           = 1U;
    ble_hs_cfg.sm_sc             = 1U;
    ble_hs_cfg.sm_our_key_dist   = BLE_SM_PAIR_KEY_DIST_ENC | BLE_SM_PAIR_KEY_DIST_ID;
    ble_hs_cfg.sm_their_key_dist = BLE_SM_PAIR_KEY_DIST_ENC | BLE_SM_PAIR_KEY_DIST_ID;

    ble_svc_gap_init();
    ble_svc_gatt_init();

    rc = ble_gatts_count_cfg(s_gatt_svcs);
    if (rc != 0) {
        ESP_LOGE(SL_GATT_TAG, "ble_gatts_count_cfg failed: rc=%d", rc);
        return SL_ERR_CRYPTO_FAIL;
    }

    rc = ble_gatts_add_svcs(s_gatt_svcs);
    if (rc != 0) {
        ESP_LOGE(SL_GATT_TAG, "ble_gatts_add_svcs failed: rc=%d", rc);
        return SL_ERR_CRYPTO_FAIL;
    }

    (void)ble_att_set_preferred_mtu((uint16_t)SL_GATT_PREFERRED_MTU);

    rc = ble_svc_gap_device_name_set(s_gatt.device_name);
    if (rc != 0) {
        ESP_LOGW(SL_GATT_TAG, "ble_svc_gap_device_name_set failed: rc=%d", rc);
    }

    ble_store_config_init();

    (void)memset(&timer_args, 0, sizeof(timer_args));
    timer_args.callback = sl_gatt_idle_timer_cb;
    timer_args.name     = "sl_ble_idle";
    err                 = esp_timer_create(&timer_args, &s_gatt.idle_timer);
    if (err != ESP_OK) {
        ESP_LOGE(SL_GATT_TAG, "Failed creating idle timer: %d", (int)err);
        return SL_ERR_CRYPTO_FAIL;
    }

    (void)memset(&timer_args, 0, sizeof(timer_args));
    timer_args.callback = sl_gatt_unpair_timer_cb;
    timer_args.name     = "sl_ble_unpair";
    err                 = esp_timer_create(&timer_args, &s_gatt.unpair_timer);
    if (err != ESP_OK) {
        (void)esp_timer_delete(s_gatt.idle_timer);
        s_gatt.idle_timer = NULL;
        ESP_LOGE(SL_GATT_TAG, "Failed creating unpair timer: %d", (int)err);
        return SL_ERR_CRYPTO_FAIL;
    }

    s_gatt.initialized = true;
    nimble_port_freertos_init(sl_gatt_host_task);
    return SL_OK;
}

sl_status_t sl_ble_gatt_send_notify(const uint8_t *data, size_t len, void *user_ctx)
{
    struct os_mbuf *om = NULL;
    int             rc = 0;

    (void)user_ctx;

    if ((data == NULL) || (len == 0U) || (len > SL_BLE_MAX_FRAME_SIZE)) {
        return SL_ERR_INVALID_ARG;
    }

    if ((!s_gatt.initialized) ||
        (s_gatt.conn_handle == BLE_HS_CONN_HANDLE_NONE) ||
        (!s_gatt.notify_enabled)) {
        return SL_ERR_STORAGE_IO;
    }

    /* Apply 20ms pacing between Fallback Chunking packets on low-MTU peers */
    if ((s_gatt.cfg.proto_ctx != NULL) &&
        (s_gatt.cfg.proto_ctx->negotiated_mtu < SL_GATT_NO_CHUNK_MTU)) {
        vTaskDelay(pdMS_TO_TICKS(SL_GATT_CHUNK_PACING_MS));
    }

    om = ble_hs_mbuf_from_flat(data, (uint16_t)len);
    if (om == NULL) {
        return SL_ERR_STORAGE_IO;
    }

    rc = ble_gatts_notify_custom(s_gatt.conn_handle, s_gatt.tx_resp_val_handle, om);
    if (rc != 0) {
        ESP_LOGE(SL_GATT_TAG, "ble_gatts_notify_custom failed: rc=%d", rc);
        return SL_ERR_STORAGE_IO;
    }

    return SL_OK;
}

sl_status_t sl_ble_gatt_clear_bonds(void)
{
    int rc = 0;

    if (!s_gatt.initialized) {
        return SL_OK;
    }

    rc = ble_store_clear();
    if (rc != 0) {
        ESP_LOGE(SL_GATT_TAG, "ble_store_clear failed: rc=%d", rc);
        return SL_ERR_STORAGE_IO;
    }

    return SL_OK;
}

sl_status_t sl_ble_gatt_start_adv(sl_ble_gatt_adv_mode_t mode)
{
    if (!s_gatt.initialized) {
        return SL_ERR_INVALID_ARG;
    }

    if ((mode != SL_BLE_ADV_MODE_SETUP) && (mode != SL_BLE_ADV_MODE_NORMAL)) {
        return SL_ERR_INVALID_ARG;
    }

    s_gatt.adv_mode = mode;

    if (!s_gatt.host_synced) {
        s_gatt.adv_pending = true;
        return SL_OK;
    }

    if (ble_gap_adv_active() != 0) {
        (void)ble_gap_adv_stop();
    }

    return sl_gatt_configure_and_start_adv(mode);
}

sl_status_t sl_ble_gatt_stop_adv(void)
{
    int rc = 0;

    if (!s_gatt.initialized) {
        return SL_OK;
    }

    s_gatt.adv_pending = false;
    if (ble_gap_adv_active() != 0) {
        rc = ble_gap_adv_stop();
        if (rc != 0) {
            return SL_ERR_CRYPTO_FAIL;
        }
    }

    return SL_OK;
}

sl_status_t sl_ble_gatt_disconnect_and_clear_bonds(void)
{
    if (!s_gatt.initialized) {
        return SL_OK;
    }

    /* Defer disconnect + bond wipe ~200ms so encrypted RESP_OK Notify finishes over the air */
    if ((s_gatt.conn_handle != BLE_HS_CONN_HANDLE_NONE) && (s_gatt.unpair_timer != NULL)) {
        s_gatt.clear_bonds_on_disconnect = true;
        (void)esp_timer_stop(s_gatt.unpair_timer);
        if (esp_timer_start_once(s_gatt.unpair_timer, SL_GATT_DEFERRED_DISC_US) == ESP_OK) {
            return SL_OK;
        }
        s_gatt.clear_bonds_on_disconnect = false;
        (void)ble_gap_terminate(s_gatt.conn_handle, BLE_ERR_REM_USER_CONN_TERM);
    }

    return sl_ble_gatt_clear_bonds();
}

bool sl_ble_gatt_has_bond(void)
{
    ble_addr_t peers[1];
    int        num_peers = 0;
    int        rc        = 0;

    if (!s_gatt.initialized) {
        return false;
    }

    (void)memset(peers, 0, sizeof(peers));
    rc = ble_store_util_bonded_peers(peers, &num_peers, 1);
    if (rc != 0) {
        return false;
    }

    return (num_peers > 0);
}
