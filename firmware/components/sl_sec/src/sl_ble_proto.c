/**
 * @file sl_ble_proto.c
 * @brief BLE v1.0 application-layer protocol state machine, EtM framing, chunking, and Audit Log Hash-Chain.
 *
 * @note Implements all 9 commands (`0x01..0x30`), single-use 16B challenge Nonce anti-replay,
 *       Encrypt-then-MAC authentication (`sl_crypto_etm_*`), 2-byte Fallback Chunking for
 *       `MTU < 185B`, paginated `RESP_LOGS_PAGE` (6 x 20B records), and `sl_audit_log_append()`.
 * @note Zero dynamic memory allocation (MISRA-C:2012 Dir 4.12 / Rule 21.3 compliant).
 */

#include "sl_ble_proto.h"
#include "mbedtls/platform_util.h"
#include "mbedtls/sha256.h"
#include "sl_crypto.h"
#include <string.h>

/** @brief Fixed 4-byte BLE common header size (`Ver | Opcode | Flags | PayloadLen`). */
#define SL_BLE_HDR_SIZE (4U)

/** @brief Encrypt-then-MAC framing overhead (`Header 4B + IV 16B + Tag 16B`). */
#define SL_BLE_ETM_OVERHEAD (36U)

/** @brief ATT Notification overhead (`Opcode 1B + Handle 2B`). */
#define SL_BLE_ATT_OVERHEAD (3U)

/** @brief 2-byte Fallback Chunking subheader (`ChunkIdx 1B + TotalChunks 1B`). */
#define SL_BLE_CHUNK_SUBHDR_SIZE (2U)

/** @brief ATT MTU threshold at or above which single-packet Notify is used without chunking. */
#define SL_BLE_MTU_NO_CHUNK (185U)

/** @brief Payload byte size of `RESP_PROVISION_SEED (0x81)`. */
#define SL_BLE_PROV_SEED_PAY_SIZE (52U)

/** @brief Payload byte size of `RESP_NONCE (0x90)`. */
#define SL_BLE_RESP_NONCE_PAY_SIZE (26U)

/** @brief Payload byte size of `RESP_OK (0x80)`. */
#define SL_BLE_RESP_OK_PAY_SIZE (8U)

/** @brief Payload byte size of `RESP_ERR (0xFF)`. */
#define SL_BLE_RESP_ERR_PAY_SIZE (2U)

/** @brief Header size prepended inside `RESP_LOGS_PAGE (0xA2)` plaintext payload. */
#define SL_BLE_LOGS_PAGE_HDR_SIZE (6U)

/** @brief Serialized Audit Log body byte size before the 8-byte `chain_hash`. */
#define SL_LOG_BODY_SIZE (12U)

/** @brief Minimum and maximum UTC timezone offsets (minutes) accepted by `CMD_SYNC_TIME`. */
#define SL_TZ_OFFSET_MIN (-720)
#define SL_TZ_OFFSET_MAX (840)

/** @brief Consecutive auth failure threshold triggering `SL_BLE_ERR_RATE_LIMITED`. */
#define SL_BLE_MAX_AUTH_FAILS (3U)

/**
 * @brief Read a 16-bit unsigned integer from Little-Endian bytes.
 */
static uint16_t read_le16(const uint8_t buf[2])
{
    return (uint16_t)(((uint32_t)buf[1] << 8U) | (uint32_t)buf[0]);
}

/**
 * @brief Read a 32-bit unsigned integer from Little-Endian bytes.
 */
static uint32_t read_le32(const uint8_t buf[4])
{
    return (((uint32_t)buf[3] << 24U) | ((uint32_t)buf[2] << 16U) |
            ((uint32_t)buf[1] << 8U) | (uint32_t)buf[0]);
}

/**
 * @brief Write a 16-bit unsigned integer into Little-Endian bytes.
 */
static void store_le16(uint16_t val, uint8_t out_buf[2])
{
    out_buf[0] = (uint8_t)((uint32_t)val & 0xFFU);
    out_buf[1] = (uint8_t)(((uint32_t)val >> 8U) & 0xFFU);
}

/**
 * @brief Write a 32-bit unsigned integer into Little-Endian bytes.
 */
static void store_le32(uint32_t val, uint8_t out_buf[4])
{
    out_buf[0] = (uint8_t)(val & 0xFFU);
    out_buf[1] = (uint8_t)((val >> 8U) & 0xFFU);
    out_buf[2] = (uint8_t)((val >> 16U) & 0xFFU);
    out_buf[3] = (uint8_t)((val >> 24U) & 0xFFU);
}

/**
 * @brief Validate that a buffer of fixed length contains only ASCII digits `'0'..'9'`.
 */
static bool is_ascii_digits(const uint8_t *buf, size_t len)
{
    bool valid = (buf != NULL) && (len > 0U);

    if (valid)
    {
        for (size_t i = 0U; i < len; ++i)
        {
            if ((buf[i] < (uint8_t)'0') || (buf[i] > (uint8_t)'9'))
            {
                valid = false;
                break;
            }
        }
    }

    return valid;
}

/**
 * @brief Reset RX fallback chunk reassembly state and wipe `rx_buf`.
 */
static void reset_rx_reassembly(sl_ble_ctx_t *ctx)
{
    ctx->rx_len = 0U;
    ctx->rx_expected_seq = 0U;
    ctx->rx_total_chunks = 0U;
    ctx->rx_in_progress = false;
    mbedtls_platform_zeroize(ctx->rx_buf, sizeof(ctx->rx_buf));
}

/**
 * @brief Transmit a complete binary BLE frame over `TX_RESP`, applying 2-byte chunking if needed.
 */
static sl_status_t tx_send_frame(const sl_ble_ctx_t *ctx, const uint8_t *frame, size_t frame_len)
{
    sl_status_t status = SL_OK;

    if ((ctx == NULL) || (ctx->cbs.send_notify == NULL) || (frame == NULL) || (frame_len == 0U))
    {
        status = SL_ERR_INVALID_ARG;
    }
    else
    {
        const uint16_t eff_mtu = (ctx->negotiated_mtu >= 6U) ? ctx->negotiated_mtu : 23U;

        if ((size_t)eff_mtu >= (frame_len + SL_BLE_ATT_OVERHEAD))
        {
            status = ctx->cbs.send_notify(frame, frame_len, ctx->cbs.user_ctx);
        }
        else
        {
            const size_t max_slice =
                (size_t)eff_mtu - (SL_BLE_ATT_OVERHEAD + SL_BLE_CHUNK_SUBHDR_SIZE);
            const size_t total_chunks = (frame_len + max_slice - 1U) / max_slice;

            if (total_chunks > 255U)
            {
                status = SL_ERR_INVALID_ARG;
            }
            else
            {
                uint8_t chunk_buf[SL_BLE_MAX_FRAME_SIZE];
                size_t offset = 0U;

                for (size_t idx = 0U; (idx < total_chunks) && (status == SL_OK); ++idx)
                {
                    const size_t remaining = frame_len - offset;
                    const size_t slice_len = (remaining < max_slice) ? remaining : max_slice;

                    chunk_buf[0] = (uint8_t)idx;
                    chunk_buf[1] = (uint8_t)total_chunks;
                    (void)memcpy(&chunk_buf[SL_BLE_CHUNK_SUBHDR_SIZE], &frame[offset], slice_len);

                    status = ctx->cbs.send_notify(
                        chunk_buf, SL_BLE_CHUNK_SUBHDR_SIZE + slice_len, ctx->cbs.user_ctx);
                    offset += slice_len;
                }
                mbedtls_platform_zeroize(chunk_buf, sizeof(chunk_buf));
            }
        }
    }

    return status;
}

/**
 * @brief Send an unencrypted Mode A `RESP_ERR (0xFF)` packet to the mobile client.
 */
static void send_resp_err(const sl_ble_ctx_t *ctx, uint8_t ref_opcode, sl_ble_err_t err_code)
{
    uint8_t frame[SL_BLE_HDR_SIZE + SL_BLE_RESP_ERR_PAY_SIZE];

    frame[0] = SL_BLE_PROTO_VERSION;
    frame[1] = (uint8_t)SL_RESP_ERR;
    frame[2] = SL_BLE_FLAG_IS_RESPONSE;
    frame[3] = (uint8_t)SL_BLE_RESP_ERR_PAY_SIZE;
    frame[4] = ref_opcode;
    frame[5] = (uint8_t)err_code;

    (void)tx_send_frame(ctx, frame, sizeof(frame));
}

/**
 * @brief Encrypt and send a Mode B response frame (`RESP_OK` or `RESP_LOGS_PAGE`).
 */
static sl_status_t send_encrypted_response(const sl_ble_ctx_t *ctx,
                                           const sl_keyset_t *keys,
                                           const uint8_t nonce[SL_NONCE_SIZE],
                                           uint8_t resp_opcode,
                                           uint8_t extra_flags,
                                           const uint8_t *plaintext,
                                           size_t pt_len)
{
    sl_status_t status = SL_OK;
    const size_t pad_len = 16U - (pt_len % 16U);
    const size_t ct_cap = pt_len + pad_len;

    if (ct_cap > (SL_BLE_MAX_FRAME_SIZE - SL_BLE_ETM_OVERHEAD))
    {
        status = SL_ERR_BUFFER_TOO_SMALL;
    }
    else
    {
        uint8_t frame[SL_BLE_MAX_FRAME_SIZE];
        size_t ct_len = ct_cap;

        (void)memset(frame, 0, sizeof(frame));
        frame[0] = SL_BLE_PROTO_VERSION;
        frame[1] = resp_opcode;
        frame[2] = (uint8_t)(SL_BLE_FLAG_ENCRYPTED | SL_BLE_FLAG_IS_RESPONSE | extra_flags);
        frame[3] = (uint8_t)ct_cap;

        status = sl_crypto_etm_encrypt(
            keys, frame, SL_BLE_HDR_SIZE, nonce, plaintext, pt_len, &frame[SL_BLE_HDR_SIZE],
            &frame[SL_BLE_HDR_SIZE + SL_IV_SIZE], &ct_len,
            &frame[SL_BLE_HDR_SIZE + SL_IV_SIZE + ct_cap]);
        if (status == SL_OK)
        {
            status = tx_send_frame(ctx, frame, SL_BLE_ETM_OVERHEAD + ct_len);
        }
        mbedtls_platform_zeroize(frame, sizeof(frame));
    }

    return status;
}

/**
 * @brief Encrypt and send an 8-byte `RESP_OK (0x80)` frame acknowledging `ref_opcode`.
 */
static sl_status_t send_resp_ok(const sl_ble_ctx_t *ctx,
                                const sl_keyset_t *keys,
                                const uint8_t nonce[SL_NONCE_SIZE],
                                uint8_t ref_opcode)
{
    uint8_t payload[SL_BLE_RESP_OK_PAY_SIZE];
    sl_status_t status;

    payload[0] = ref_opcode;
    payload[1] = ctx->lock_state;
    store_le16(ctx->batt_mv, &payload[2]);
    store_le32(ctx->current_utc_sec, &payload[4]);

    status = send_encrypted_response(ctx, keys, nonce, (uint8_t)SL_RESP_OK, 0U, payload,
                                     sizeof(payload));
    mbedtls_platform_zeroize(payload, sizeof(payload));

    return status;
}

/**
 * @brief Handle unencrypted Mode A frames (`CMD_PROVISION_INIT` and `CMD_HELLO` only).
 */
static sl_status_t handle_mode_a_frame(sl_ble_ctx_t *ctx,
                                       uint8_t opcode,
                                       uint8_t flags,
                                       uint8_t payload_len)
{
    sl_status_t status = SL_OK;

    if (((flags & SL_BLE_FLAG_IS_RESPONSE) != 0U) || (payload_len != 0U))
    {
        send_resp_err(ctx, opcode, SL_BLE_ERR_INVALID_FRAME);
        status = SL_ERR_INVALID_ARG;
    }
    else if (opcode == (uint8_t)SL_CMD_PROVISION_INIT)
    {
        if ((!ctx->setup_mode) || ctx->provisioned)
        {
            send_resp_err(ctx, opcode, SL_BLE_ERR_INVALID_STATE);
            status = SL_ERR_INVALID_ARG;
        }
        else if ((sl_crypto_random_bytes(ctx->pending_seed, SL_KEY_SIZE_32B) != SL_OK) ||
                 (sl_crypto_random_bytes(ctx->pending_confirm_nonce, SL_NONCE_SIZE) != SL_OK))
        {
            mbedtls_platform_zeroize(ctx->pending_seed, sizeof(ctx->pending_seed));
            mbedtls_platform_zeroize(ctx->pending_confirm_nonce,
                                     sizeof(ctx->pending_confirm_nonce));
            send_resp_err(ctx, opcode, SL_BLE_ERR_STORAGE_FAIL);
            status = SL_ERR_CRYPTO_FAIL;
        }
        else
        {
            uint8_t resp[SL_BLE_HDR_SIZE + SL_BLE_PROV_SEED_PAY_SIZE];

            ctx->provision_pending = true;
            resp[0] = SL_BLE_PROTO_VERSION;
            resp[1] = (uint8_t)SL_RESP_PROVISION_SEED;
            resp[2] = SL_BLE_FLAG_IS_RESPONSE;
            resp[3] = (uint8_t)SL_BLE_PROV_SEED_PAY_SIZE;
            (void)memcpy(&resp[4U], ctx->pending_seed, SL_KEY_SIZE_32B);
            (void)memcpy(&resp[36U], ctx->pending_confirm_nonce, SL_NONCE_SIZE);
            store_le32(ctx->device_id, &resp[52U]);

            status = tx_send_frame(ctx, resp, sizeof(resp));
            mbedtls_platform_zeroize(resp, sizeof(resp));
        }
    }
    else if (opcode == (uint8_t)SL_CMD_HELLO)
    {
        if (!ctx->provisioned)
        {
            send_resp_err(ctx, opcode, SL_BLE_ERR_INVALID_STATE);
            status = SL_ERR_INVALID_ARG;
        }
        else if (sl_crypto_random_bytes(ctx->session_nonce, SL_NONCE_SIZE) != SL_OK)
        {
            ctx->nonce_valid = false;
            send_resp_err(ctx, opcode, SL_BLE_ERR_STORAGE_FAIL);
            status = SL_ERR_CRYPTO_FAIL;
        }
        else
        {
            uint8_t anchor[SL_CHAIN_HASH_SIZE];
            uint8_t resp[SL_BLE_HDR_SIZE + SL_BLE_RESP_NONCE_PAY_SIZE];

            (void)memset(anchor, 0, sizeof(anchor));
            if (ctx->storage != NULL)
            {
                if (ctx->storage->load_anchor_chain_hash(anchor) != SL_OK)
                {
                    (void)memset(anchor, 0, sizeof(anchor));
                }
            }

            ctx->nonce_valid = true;
            resp[0] = SL_BLE_PROTO_VERSION;
            resp[1] = (uint8_t)SL_RESP_NONCE;
            resp[2] = SL_BLE_FLAG_IS_RESPONSE;
            resp[3] = (uint8_t)SL_BLE_RESP_NONCE_PAY_SIZE;
            (void)memcpy(&resp[4U], ctx->session_nonce, SL_NONCE_SIZE);
            resp[20U] = ctx->lock_state;
            resp[21U] = ctx->rtc_trusted ? 1U : 0U;
            (void)memcpy(&resp[22U], anchor, SL_CHAIN_HASH_SIZE);

            status = tx_send_frame(ctx, resp, sizeof(resp));
            mbedtls_platform_zeroize(resp, sizeof(resp));
        }
    }
    else
    {
        /* Reject any non-Mode-A command sent with FLAG_ENCRYPTED == 0 */
        send_resp_err(ctx, opcode, SL_BLE_ERR_INVALID_FRAME);
        status = SL_ERR_INVALID_ARG;
    }

    return status;
}

/**
 * @brief Handle encrypted `CMD_PROVISION_CONFIRM (0x02)` proof-of-possession frame.
 */
static sl_status_t handle_provision_confirm(sl_ble_ctx_t *ctx,
                                            const uint8_t *frame,
                                            size_t payload_len)
{
    sl_status_t status = SL_OK;

    if (!ctx->provision_pending)
    {
        send_resp_err(ctx, (uint8_t)SL_CMD_PROVISION_CONFIRM, SL_BLE_ERR_INVALID_STATE);
        status = SL_ERR_INVALID_ARG;
    }
    else
    {
        sl_keyset_t prov_keys;
        uint8_t local_nonce[SL_NONCE_SIZE];
        uint8_t pt[SL_BLE_MAX_FRAME_SIZE];
        size_t pt_len = sizeof(pt);

        (void)memset(&prov_keys, 0, sizeof(prov_keys));
        (void)memcpy(local_nonce, ctx->pending_confirm_nonce, SL_NONCE_SIZE);
        ctx->provision_pending = false;

        status = sl_crypto_derive_keys(ctx->pending_seed, ctx->device_id, &prov_keys);
        if (status == SL_OK)
        {
            status = sl_crypto_etm_decrypt(&prov_keys, frame, SL_BLE_HDR_SIZE, local_nonce,
                                           &frame[SL_BLE_HDR_SIZE],
                                           &frame[SL_BLE_HDR_SIZE + SL_IV_SIZE], payload_len,
                                           &frame[SL_BLE_HDR_SIZE + SL_IV_SIZE + payload_len], pt,
                                           &pt_len);
            if (status != SL_OK)
            {
                send_resp_err(ctx, (uint8_t)SL_CMD_PROVISION_CONFIRM, SL_BLE_ERR_HMAC_FAILED);
            }
            else if ((pt_len != 4U) || (read_le32(pt) != SL_BLE_PROVISION_CONFIRM_MAGIC))
            {
                send_resp_err(ctx, (uint8_t)SL_CMD_PROVISION_CONFIRM, SL_BLE_ERR_INVALID_FRAME);
                status = SL_ERR_AUTH_FAIL;
            }
            else
            {
                if (ctx->storage != NULL)
                {
                    if (ctx->storage->save_master_seed(ctx->pending_seed, ctx->device_id) !=
                        SL_OK)
                    {
                        status = SL_ERR_STORAGE_IO;
                    }
                }
                if ((status == SL_OK) && (ctx->cbs.on_provision_confirm != NULL))
                {
                    status = ctx->cbs.on_provision_confirm(ctx->cbs.user_ctx);
                }

                if (status != SL_OK)
                {
                    send_resp_err(ctx, (uint8_t)SL_CMD_PROVISION_CONFIRM, SL_BLE_ERR_STORAGE_FAIL);
                }
                else
                {
                    ctx->keys = prov_keys;
                    ctx->provisioned = true;
                    ctx->setup_mode = false;
                    status = send_resp_ok(ctx, &ctx->keys, local_nonce,
                                          (uint8_t)SL_CMD_PROVISION_CONFIRM);
                }
            }
        }
        else
        {
            send_resp_err(ctx, (uint8_t)SL_CMD_PROVISION_CONFIRM, SL_BLE_ERR_STORAGE_FAIL);
        }

        mbedtls_platform_zeroize(ctx->pending_seed, sizeof(ctx->pending_seed));
        mbedtls_platform_zeroize(ctx->pending_confirm_nonce, sizeof(ctx->pending_confirm_nonce));
        mbedtls_platform_zeroize(&prov_keys, sizeof(prov_keys));
        mbedtls_platform_zeroize(local_nonce, sizeof(local_nonce));
        mbedtls_platform_zeroize(pt, sizeof(pt));
    }

    return status;
}

/**
 * @brief Dispatch an authenticated Mode B operational command (`0x20..0x30`).
 */
static sl_status_t dispatch_operational_cmd(sl_ble_ctx_t *ctx,
                                            uint8_t opcode,
                                            const uint8_t local_nonce[SL_NONCE_SIZE],
                                            const uint8_t *pt,
                                            size_t pt_len)
{
    sl_status_t status = SL_OK;

    switch (opcode)
    {
        case (uint8_t)SL_CMD_UNLOCK:
            if ((pt_len != 4U) || (pt[0] != 0x01U))
            {
                send_resp_err(ctx, opcode, SL_BLE_ERR_INVALID_FRAME);
                status = SL_ERR_INVALID_ARG;
            }
            else
            {
                if (ctx->cbs.on_unlock != NULL)
                {
                    status = ctx->cbs.on_unlock(ctx->cbs.user_ctx);
                }
                if (status == SL_OK)
                {
                    status = send_resp_ok(ctx, &ctx->keys, local_nonce, opcode);
                }
                else
                {
                    send_resp_err(ctx, opcode, SL_BLE_ERR_MOTOR_JAM);
                }
            }
            break;

        case (uint8_t)SL_CMD_SYNC_TIME:
            if (pt_len != 6U)
            {
                send_resp_err(ctx, opcode, SL_BLE_ERR_INVALID_FRAME);
                status = SL_ERR_INVALID_ARG;
            }
            else
            {
                const uint32_t epoch_utc = read_le32(&pt[0]);
                const uint16_t tz_raw = read_le16(&pt[4]);
                const int16_t tz_offset = (int16_t)tz_raw;

                if ((epoch_utc < SL_RTC_MIN_VALID_UTC) || (tz_offset < SL_TZ_OFFSET_MIN) ||
                    (tz_offset > SL_TZ_OFFSET_MAX))
                {
                    send_resp_err(ctx, opcode, SL_BLE_ERR_INVALID_FRAME);
                    status = SL_ERR_INVALID_ARG;
                }
                else
                {
                    if (ctx->cbs.on_sync_time != NULL)
                    {
                        status = ctx->cbs.on_sync_time(epoch_utc, ctx->cbs.user_ctx);
                    }
                    if ((status == SL_OK) && (ctx->storage != NULL))
                    {
                        status = ctx->storage->save_rtc_state(epoch_utc, true);
                    }
                    if (status == SL_OK)
                    {
                        ctx->rtc_trusted = true;
                        ctx->current_utc_sec = epoch_utc;
                        status = send_resp_ok(ctx, &ctx->keys, local_nonce, opcode);
                    }
                    else
                    {
                        send_resp_err(ctx, opcode, SL_BLE_ERR_STORAGE_FAIL);
                    }
                }
            }
            break;

        case (uint8_t)SL_CMD_GET_LOGS:
            if (pt_len != 3U)
            {
                send_resp_err(ctx, opcode, SL_BLE_ERR_INVALID_FRAME);
                status = SL_ERR_INVALID_ARG;
            }
            else
            {
                const uint16_t start_idx = read_le16(&pt[0]);
                const uint8_t req_max = pt[2];

                if (req_max == 0U)
                {
                    send_resp_err(ctx, opcode, SL_BLE_ERR_INVALID_FRAME);
                    status = SL_ERR_INVALID_ARG;
                }
                else
                {
                    const uint8_t capped = (req_max > (uint8_t)SL_LOGS_PER_PAGE)
                                               ? (uint8_t)SL_LOGS_PER_PAGE
                                               : req_max;
                    uint8_t page_buf[SL_BLE_LOGS_PAGE_HDR_SIZE +
                                     (SL_LOGS_PER_PAGE * SL_LOG_RECORD_SIZE)];
                    uint8_t count = 0U;
                    bool has_more = false;

                    if (ctx->cbs.on_get_logs != NULL)
                    {
                        status = ctx->cbs.on_get_logs(
                            start_idx, capped, &page_buf[SL_BLE_LOGS_PAGE_HDR_SIZE], &count,
                            &has_more, ctx->cbs.user_ctx);
                    }
                    else if (ctx->storage != NULL)
                    {
                        status = ctx->storage->log_get_page(
                            start_idx, capped, &page_buf[SL_BLE_LOGS_PAGE_HDR_SIZE], &count,
                            &has_more);
                    }
                    else
                    {
                        status = SL_ERR_STORAGE_IO;
                    }

                    if ((status == SL_OK) && (count <= (uint8_t)SL_LOGS_PER_PAGE))
                    {
                        uint16_t total_logs;

                        if (ctx->storage != NULL)
                        {
                            total_logs = ctx->storage->log_get_total_count();
                        }
                        else
                        {
                            total_logs =
                                (uint16_t)((uint32_t)start_idx + (uint32_t)count +
                                           (has_more ? 1U : 0U));
                        }

                        store_le16(total_logs, &page_buf[0]);
                        store_le16(start_idx, &page_buf[2]);
                        page_buf[4] = count;
                        page_buf[5] = 0U;

                        status = send_encrypted_response(
                            ctx, &ctx->keys, local_nonce, (uint8_t)SL_RESP_LOGS_PAGE,
                            has_more ? SL_BLE_FLAG_HAS_MORE : 0U, page_buf,
                            SL_BLE_LOGS_PAGE_HDR_SIZE + ((size_t)count * SL_LOG_RECORD_SIZE));
                    }
                    else
                    {
                        send_resp_err(ctx, opcode, SL_BLE_ERR_STORAGE_FAIL);
                        if (status == SL_OK)
                        {
                            status = SL_ERR_INVALID_ARG;
                        }
                    }
                    mbedtls_platform_zeroize(page_buf, sizeof(page_buf));
                }
            }
            break;

        case (uint8_t)SL_CMD_CHANGE_MASTER_PIN:
            if ((pt_len != (1U + SL_MASTER_PIN_LEN)) || (pt[0] != (uint8_t)SL_MASTER_PIN_LEN) ||
                (!is_ascii_digits(&pt[1], SL_MASTER_PIN_LEN)))
            {
                send_resp_err(ctx, opcode, SL_BLE_ERR_INVALID_FRAME);
                status = SL_ERR_INVALID_ARG;
            }
            else
            {
                if (ctx->cbs.on_change_master_pin != NULL)
                {
                    status =
                        ctx->cbs.on_change_master_pin((const char *)&pt[1], ctx->cbs.user_ctx);
                }
                if (status == SL_OK)
                {
                    status = send_resp_ok(ctx, &ctx->keys, local_nonce, opcode);
                }
                else
                {
                    send_resp_err(ctx, opcode, SL_BLE_ERR_STORAGE_FAIL);
                }
            }
            break;

        case (uint8_t)SL_CMD_BLACKLIST_PIN:
            if (pt_len != (SL_PIN_HASH_SIZE + 4U))
            {
                send_resp_err(ctx, opcode, SL_BLE_ERR_INVALID_FRAME);
                status = SL_ERR_INVALID_ARG;
            }
            else
            {
                const uint32_t expire_hour = read_le32(&pt[SL_PIN_HASH_SIZE]);

                if (ctx->cbs.on_blacklist_pin != NULL)
                {
                    status = ctx->cbs.on_blacklist_pin(pt, expire_hour, ctx->cbs.user_ctx);
                }
                else if (ctx->storage != NULL)
                {
                    status = ctx->storage->bl_add(pt, expire_hour);
                }
                else
                {
                    status = SL_ERR_STORAGE_IO;
                }

                if (status == SL_OK)
                {
                    status = send_resp_ok(ctx, &ctx->keys, local_nonce, opcode);
                }
                else
                {
                    send_resp_err(ctx, opcode, SL_BLE_ERR_STORAGE_FAIL);
                }
            }
            break;

        case (uint8_t)SL_CMD_UNPAIR:
            if ((pt_len != 4U) || (read_le32(pt) != SL_BLE_UNPAIR_MAGIC))
            {
                send_resp_err(ctx, opcode, SL_BLE_ERR_INVALID_FRAME);
                status = SL_ERR_INVALID_ARG;
            }
            else
            {
                /* Transmit RESP_OK BEFORE wiping keys and triggering bond clear/disconnect */
                status = send_resp_ok(ctx, &ctx->keys, local_nonce, opcode);
                mbedtls_platform_zeroize(&ctx->keys, sizeof(ctx->keys));
                mbedtls_platform_zeroize(ctx->session_nonce, sizeof(ctx->session_nonce));
                ctx->nonce_valid = false;
                ctx->provisioned = false;
                ctx->provision_pending = false;

                if (ctx->storage != NULL)
                {
                    (void)ctx->storage->wipe_all_credentials();
                }
                if (ctx->cbs.on_unpair != NULL)
                {
                    const sl_status_t unpair_st = ctx->cbs.on_unpair(ctx->cbs.user_ctx);
                    if ((status == SL_OK) && (unpair_st != SL_OK))
                    {
                        status = unpair_st;
                    }
                }
            }
            break;

        default:
            send_resp_err(ctx, opcode, SL_BLE_ERR_INVALID_FRAME);
            status = SL_ERR_INVALID_ARG;
            break;
    }

    return status;
}

/**
 * @brief Validate, authenticate (EtM), and process a complete BLE v1.0 wire frame.
 */
static sl_status_t process_complete_frame(sl_ble_ctx_t *ctx,
                                          const uint8_t *frame,
                                          size_t frame_len)
{
    sl_status_t status = SL_OK;

    if (frame_len < SL_BLE_HDR_SIZE)
    {
        send_resp_err(ctx, 0x00U, SL_BLE_ERR_INVALID_FRAME);
        status = SL_ERR_INVALID_ARG;
    }
    else
    {
        const uint8_t ver = frame[0];
        const uint8_t opcode = frame[1];
        const uint8_t flags = frame[2];
        const uint8_t payload_len = frame[3];

        if ((ver != SL_BLE_PROTO_VERSION) ||
            ((flags & (uint8_t)(~SL_BLE_FLAG_VALID_MASK)) != 0U))
        {
            send_resp_err(ctx, opcode, SL_BLE_ERR_INVALID_FRAME);
            status = SL_ERR_INVALID_ARG;
        }
        else if ((flags & SL_BLE_FLAG_ENCRYPTED) == 0U)
        {
            if (frame_len != (SL_BLE_HDR_SIZE + (size_t)payload_len))
            {
                send_resp_err(ctx, opcode, SL_BLE_ERR_INVALID_FRAME);
                status = SL_ERR_INVALID_ARG;
            }
            else
            {
                status = handle_mode_a_frame(ctx, opcode, flags, payload_len);
            }
        }
        else
        {
            if ((payload_len < 16U) || ((payload_len % 16U) != 0U) ||
                (frame_len != (SL_BLE_ETM_OVERHEAD + (size_t)payload_len)))
            {
                send_resp_err(ctx, opcode, SL_BLE_ERR_INVALID_FRAME);
                status = SL_ERR_INVALID_ARG;
            }
            else if (opcode == (uint8_t)SL_CMD_PROVISION_CONFIRM)
            {
                status = handle_provision_confirm(ctx, frame, (size_t)payload_len);
            }
            else if (!ctx->provisioned)
            {
                send_resp_err(ctx, opcode, SL_BLE_ERR_INVALID_STATE);
                status = SL_ERR_INVALID_ARG;
            }
            else if (!ctx->nonce_valid)
            {
                if (ctx->storage != NULL)
                {
                    static const uint8_t zero_id[SL_PIN_SHORT_ID_SIZE] = {0U, 0U, 0U, 0U};
                    (void)sl_audit_log_append(ctx->storage, ctx->current_utc_sec,
                                              SL_LOG_EVT_BLE_REPLAY_REJECTED,
                                              (uint8_t)SL_BLE_ERR_NONCE_INVALID, zero_id);
                }
                send_resp_err(ctx, opcode, SL_BLE_ERR_NONCE_INVALID);
                status = SL_ERR_REPLAY_DETECTED;
            }
            else
            {
                uint8_t local_nonce[SL_NONCE_SIZE];
                uint8_t pt[SL_BLE_MAX_FRAME_SIZE];
                size_t pt_len = sizeof(pt);

                /* Single-use Nonce: copy locally and wipe context copy BEFORE decryption */
                (void)memcpy(local_nonce, ctx->session_nonce, SL_NONCE_SIZE);
                mbedtls_platform_zeroize(ctx->session_nonce, sizeof(ctx->session_nonce));
                ctx->nonce_valid = false;

                status = sl_crypto_etm_decrypt(
                    &ctx->keys, frame, SL_BLE_HDR_SIZE, local_nonce, &frame[SL_BLE_HDR_SIZE],
                    &frame[SL_BLE_HDR_SIZE + SL_IV_SIZE], (size_t)payload_len,
                    &frame[SL_BLE_HDR_SIZE + SL_IV_SIZE + (size_t)payload_len], pt, &pt_len);
                if (status != SL_OK)
                {
                    ctx->auth_fail_count = (uint8_t)(ctx->auth_fail_count + 1U);
                    const sl_ble_err_t ble_err = (ctx->auth_fail_count >= SL_BLE_MAX_AUTH_FAILS)
                                                     ? SL_BLE_ERR_RATE_LIMITED
                                                     : SL_BLE_ERR_HMAC_FAILED;
                    send_resp_err(ctx, opcode, ble_err);
                }
                else
                {
                    ctx->auth_fail_count = 0U;
                    status = dispatch_operational_cmd(ctx, opcode, local_nonce, pt, pt_len);
                }

                mbedtls_platform_zeroize(local_nonce, sizeof(local_nonce));
                mbedtls_platform_zeroize(pt, sizeof(pt));
            }
        }
    }

    return status;
}

/**
 * @brief Initialize the BLE protocol context using caller-allocated static memory.
 */
/* cppcheck-suppress misra-c2012-8.7 ; public sl_ble_proto API */
sl_status_t sl_ble_init(sl_ble_ctx_t *ctx,
                        const sl_keyset_t *keys,
                        const sl_ble_callbacks_t *cbs)
{
    sl_status_t status = SL_OK;

    if ((ctx == NULL) || (keys == NULL) || (cbs == NULL) || (cbs->send_notify == NULL))
    {
        status = SL_ERR_INVALID_ARG;
    }
    else
    {
        (void)memset(ctx, 0, sizeof(*ctx));
        ctx->keys = *keys;
        ctx->cbs = *cbs;
        ctx->negotiated_mtu = 23U;
        ctx->rtc_trusted = true;
        ctx->initialized = true;
    }

    return status;
}

/**
 * @brief Notify protocol layer of a new BLE connection and initial ATT MTU.
 */
/* cppcheck-suppress misra-c2012-8.7 ; public sl_ble_proto API */
void sl_ble_on_connect(sl_ble_ctx_t *ctx, uint16_t negotiated_mtu)
{
    if ((ctx != NULL) && ctx->initialized)
    {
        ctx->connected = true;
        ctx->negotiated_mtu = (negotiated_mtu >= 6U) ? negotiated_mtu : 23U;
        ctx->nonce_valid = false;
        ctx->provision_pending = false;
        ctx->auth_fail_count = 0U;
        mbedtls_platform_zeroize(ctx->session_nonce, sizeof(ctx->session_nonce));
        mbedtls_platform_zeroize(ctx->pending_seed, sizeof(ctx->pending_seed));
        mbedtls_platform_zeroize(ctx->pending_confirm_nonce, sizeof(ctx->pending_confirm_nonce));
        reset_rx_reassembly(ctx);
    }
}

/**
 * @brief Notify protocol layer of BLE disconnection; wipes session Nonce and RX buffers.
 */
/* cppcheck-suppress misra-c2012-8.7 ; public sl_ble_proto API */
void sl_ble_on_disconnect(sl_ble_ctx_t *ctx)
{
    if ((ctx != NULL) && ctx->initialized)
    {
        ctx->connected = false;
        ctx->nonce_valid = false;
        ctx->provision_pending = false;
        ctx->auth_fail_count = 0U;
        mbedtls_platform_zeroize(ctx->session_nonce, sizeof(ctx->session_nonce));
        mbedtls_platform_zeroize(ctx->pending_seed, sizeof(ctx->pending_seed));
        mbedtls_platform_zeroize(ctx->pending_confirm_nonce, sizeof(ctx->pending_confirm_nonce));
        reset_rx_reassembly(ctx);
    }
}

/**
 * @brief Update negotiated ATT MTU (disables chunking when `new_mtu >= 185`).
 */
/* cppcheck-suppress misra-c2012-8.7 ; public sl_ble_proto API */
void sl_ble_on_mtu_changed(sl_ble_ctx_t *ctx, uint16_t new_mtu)
{
    if ((ctx != NULL) && ctx->initialized)
    {
        ctx->negotiated_mtu = (new_mtu >= 6U) ? new_mtu : 23U;
    }
}

/**
 * @brief Process incoming bytes written to GATT `RX_CMD` characteristic.
 */
/* cppcheck-suppress misra-c2012-8.7 ; public sl_ble_proto API */
sl_status_t sl_ble_on_rx_chunk(sl_ble_ctx_t *ctx, const uint8_t *data, size_t len)
{
    sl_status_t status = SL_OK;

    if ((ctx == NULL) || (!ctx->initialized) || (!ctx->connected) || (data == NULL) ||
        (len == 0U))
    {
        status = SL_ERR_INVALID_ARG;
    }
    else if (len > SL_BLE_MAX_FRAME_SIZE)
    {
        reset_rx_reassembly(ctx);
        send_resp_err(ctx, 0x00U, SL_BLE_ERR_INVALID_FRAME);
        status = SL_ERR_BUFFER_TOO_SMALL;
    }
    else
    {
        const bool start_chunk = (ctx->negotiated_mtu < SL_BLE_MTU_NO_CHUNK) &&
                                 (!ctx->rx_in_progress) && (len >= 3U) && (data[0] == 0x00U) &&
                                 (data[1] >= 2U);

        if (ctx->rx_in_progress || start_chunk)
        {
            if (len <= SL_BLE_CHUNK_SUBHDR_SIZE)
            {
                reset_rx_reassembly(ctx);
                send_resp_err(ctx, 0x00U, SL_BLE_ERR_INVALID_FRAME);
                status = SL_ERR_INVALID_ARG;
            }
            else
            {
                const uint8_t chunk_idx = data[0];
                const uint8_t total_chunks = data[1];
                const size_t slice_len = len - SL_BLE_CHUNK_SUBHDR_SIZE;

                if (!ctx->rx_in_progress)
                {
                    ctx->rx_total_chunks = total_chunks;
                    ctx->rx_expected_seq = 0U;
                    ctx->rx_len = 0U;
                    ctx->rx_in_progress = true;
                }

                if ((chunk_idx != ctx->rx_expected_seq) || (total_chunks != ctx->rx_total_chunks))
                {
                    reset_rx_reassembly(ctx);
                    send_resp_err(ctx, 0x00U, SL_BLE_ERR_INVALID_FRAME);
                    status = SL_ERR_INVALID_ARG;
                }
                else if ((ctx->rx_len + slice_len) > SL_BLE_MAX_FRAME_SIZE)
                {
                    reset_rx_reassembly(ctx);
                    send_resp_err(ctx, 0x00U, SL_BLE_ERR_INVALID_FRAME);
                    status = SL_ERR_BUFFER_TOO_SMALL;
                }
                else
                {
                    (void)memcpy(&ctx->rx_buf[ctx->rx_len], &data[SL_BLE_CHUNK_SUBHDR_SIZE],
                                 slice_len);
                    ctx->rx_len += slice_len;
                    ctx->rx_expected_seq = (uint8_t)(ctx->rx_expected_seq + 1U);

                    if (ctx->rx_expected_seq < ctx->rx_total_chunks)
                    {
                        status = SL_ERR_CHUNK_INCOMPLETE;
                    }
                    else
                    {
                        uint8_t full_frame[SL_BLE_MAX_FRAME_SIZE];
                        const size_t full_len = ctx->rx_len;

                        (void)memcpy(full_frame, ctx->rx_buf, full_len);
                        reset_rx_reassembly(ctx);
                        status = process_complete_frame(ctx, full_frame, full_len);
                        mbedtls_platform_zeroize(full_frame, sizeof(full_frame));
                    }
                }
            }
        }
        else
        {
            status = process_complete_frame(ctx, data, len);
        }
    }

    return status;
}

/**
 * @brief Replace the active keyset in `ctx`.
 */
/* cppcheck-suppress misra-c2012-8.7 ; public sl_ble_proto API */
void sl_ble_update_keys(sl_ble_ctx_t *ctx, const sl_keyset_t *new_keys)
{
    if ((ctx != NULL) && ctx->initialized && (new_keys != NULL))
    {
        ctx->keys = *new_keys;
    }
}

/**
 * @brief Zeroize all keys, Nonces, provisional seeds, and RX buffers inside `ctx`.
 */
/* cppcheck-suppress misra-c2012-8.7 ; public sl_ble_proto API */
void sl_ble_deinit(sl_ble_ctx_t *ctx)
{
    if (ctx != NULL)
    {
        mbedtls_platform_zeroize(ctx, sizeof(*ctx));
    }
}

/**
 * @brief Attach a storage vtable to `ctx`.
 */
/* cppcheck-suppress misra-c2012-8.7 ; public sl_ble_proto API */
void sl_ble_attach_storage(sl_ble_ctx_t *ctx, const sl_storage_if_t *storage)
{
    if ((ctx != NULL) && ctx->initialized)
    {
        ctx->storage = storage;
    }
}

/**
 * @brief Update live lock telemetry reflected in `RESP_NONCE`, `RESP_OK`, and audit logs.
 */
/* cppcheck-suppress misra-c2012-8.7 ; public sl_ble_proto API */
void sl_ble_set_runtime_state(sl_ble_ctx_t *ctx,
                              uint8_t lock_state,
                              bool rtc_trusted,
                              uint16_t batt_mv,
                              uint32_t current_utc_sec)
{
    if ((ctx != NULL) && ctx->initialized)
    {
        ctx->lock_state = lock_state;
        ctx->rtc_trusted = rtc_trusted;
        ctx->batt_mv = batt_mv;
        ctx->current_utc_sec = current_utc_sec;
    }
}

/**
 * @brief Configure device identifier and pairing lifecycle state.
 */
/* cppcheck-suppress misra-c2012-8.7 ; public sl_ble_proto API */
void sl_ble_set_provision_state(sl_ble_ctx_t *ctx,
                                uint32_t device_id,
                                bool setup_mode,
                                bool provisioned)
{
    if ((ctx != NULL) && ctx->initialized)
    {
        ctx->device_id = device_id;
        ctx->setup_mode = setup_mode;
        ctx->provisioned = provisioned;
    }
}

/**
 * @brief Serialize a 20-byte hash-chained Audit Log record and append it to `storage`.
 */
/* cppcheck-suppress staticFunction ; public Audit Log API called by sl_core and host tests */
sl_status_t sl_audit_log_append(const sl_storage_if_t *storage,
                                uint32_t timestamp_utc,
                                sl_log_event_t event_type,
                                uint8_t result_code,
                                const uint8_t pin_short_id[SL_PIN_SHORT_ID_SIZE])
{
    sl_status_t status = SL_OK;

    if ((storage == NULL) || (storage->log_get_total_count == NULL) ||
        (storage->log_get_page == NULL) || (storage->log_append == NULL))
    {
        status = SL_ERR_INVALID_ARG;
    }
    else
    {
        sl_audit_log_record_t rec;
        uint8_t prev_hash[SL_CHAIN_HASH_SIZE];
        uint8_t raw[SL_LOG_RECORD_SIZE];
        uint8_t sha_in[SL_CHAIN_HASH_SIZE + SL_LOG_BODY_SIZE];
        uint8_t sha_digest[SL_KEY_SIZE_32B];
        const uint16_t total_count = storage->log_get_total_count();

        (void)memset(&rec, 0, sizeof(rec));
        (void)memset(prev_hash, 0, sizeof(prev_hash));

        if (total_count == 0U)
        {
            rec.log_id = 1U;
        }
        else
        {
            uint8_t prev_rec[SL_LOG_RECORD_SIZE];
            uint8_t got = 0U;
            bool has_more = false;

            if ((storage->log_get_page((uint16_t)(total_count - 1U), 1U, prev_rec, &got,
                                       &has_more) != SL_OK) ||
                (got != 1U))
            {
                status = SL_ERR_STORAGE_IO;
            }
            else
            {
                const uint16_t last_id = read_le16(&prev_rec[0]);
                rec.log_id = (uint16_t)(last_id + 1U);
                (void)memcpy(prev_hash, &prev_rec[SL_LOG_BODY_SIZE], SL_CHAIN_HASH_SIZE);
            }
        }

        if (status == SL_OK)
        {
            rec.timestamp_utc = timestamp_utc;
            rec.event_type = (uint8_t)event_type;
            rec.result_code = result_code;
            if (pin_short_id != NULL)
            {
                (void)memcpy(rec.pin_short_id, pin_short_id, SL_PIN_SHORT_ID_SIZE);
            }

            store_le16(rec.log_id, &raw[0]);
            store_le32(rec.timestamp_utc, &raw[2]);
            raw[6] = rec.event_type;
            raw[7] = rec.result_code;
            (void)memcpy(&raw[8], rec.pin_short_id, SL_PIN_SHORT_ID_SIZE);

            (void)memcpy(sha_in, prev_hash, SL_CHAIN_HASH_SIZE);
            (void)memcpy(&sha_in[SL_CHAIN_HASH_SIZE], raw, SL_LOG_BODY_SIZE);

            if (mbedtls_sha256(sha_in, sizeof(sha_in), sha_digest, 0) != 0)
            {
                status = SL_ERR_CRYPTO_FAIL;
            }
            else
            {
                (void)memcpy(rec.chain_hash, sha_digest, SL_CHAIN_HASH_SIZE);
                (void)memcpy(&raw[SL_LOG_BODY_SIZE], rec.chain_hash, SL_CHAIN_HASH_SIZE);
                status = storage->log_append(raw);
            }
        }

        mbedtls_platform_zeroize(sha_in, sizeof(sha_in));
        mbedtls_platform_zeroize(sha_digest, sizeof(sha_digest));
    }

    return status;
}
