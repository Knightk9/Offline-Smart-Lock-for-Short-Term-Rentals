#include "unity.h"
#include "sl_types.h"
#include "sl_crypto.h"
#include "sl_storage.h"
#include "sl_offline_pin.h"
#include "sl_ble_proto.h"
#include "sl_ble_gatt.h"

void setUp(void)
{
}

void tearDown(void)
{
}

static void test_sl_types_sizes_and_constants(void)
{
    TEST_ASSERT_EQUAL_UINT32(16U, SL_KEY_SIZE_16B);
    TEST_ASSERT_EQUAL_UINT32(32U, SL_KEY_SIZE_32B);
    TEST_ASSERT_EQUAL_UINT32(20U, SL_LOG_RECORD_SIZE);
    TEST_ASSERT_EQUAL_UINT32(80U, (uint32_t)sizeof(sl_keyset_t));
    TEST_ASSERT_EQUAL_UINT32(16U, (uint32_t)sizeof(sl_whitelist_entry_t));
    TEST_ASSERT_EQUAL_UINT32(12U, (uint32_t)sizeof(sl_used_otp_entry_t));
    TEST_ASSERT_EQUAL_UINT32(12U, (uint32_t)sizeof(sl_blacklist_entry_t));
}

static void test_sl_opcodes_and_events(void)
{
    TEST_ASSERT_EQUAL_INT32(0x01, (int32_t)SL_CMD_PROVISION_INIT);
    TEST_ASSERT_EQUAL_INT32(0x30, (int32_t)SL_CMD_UNPAIR);
    TEST_ASSERT_EQUAL_INT32(0x01, (int32_t)SL_LOG_EVT_BLE_UNLOCK);
    TEST_ASSERT_EQUAL_INT32(0x09, (int32_t)SL_LOG_EVT_DOOR_FORCED_OPEN);
}

int main(void)
{
    UNITY_BEGIN();
    RUN_TEST(test_sl_types_sizes_and_constants);
    RUN_TEST(test_sl_opcodes_and_events);
    return UNITY_END();
}
