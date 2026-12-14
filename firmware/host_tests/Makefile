CC := gcc
CPPCHECK := cppcheck
GCOV := gcov

SL_SEC_INC := ../components/sl_sec/include
SL_SEC_SRC_DIR := ../components/sl_sec/src

MBEDTLS_ROOT ?= /home/khanh/.espressif/v5.5.6/esp-idf/components/mbedtls/mbedtls
MBEDTLS_INC := $(MBEDTLS_ROOT)/include
MBEDTLS_LIB := $(MBEDTLS_ROOT)/library
MBEDTLS_DEF := -DMBEDTLS_CONFIG_FILE='"mbedtls_host_config.h"'

# Host-portable C sources from sl_sec (append sl_offline_pin.c, sl_ble_proto.c in later steps)
SL_SEC_SRCS := \
	$(SL_SEC_SRC_DIR)/sl_crypto.c \
	$(SL_SEC_SRC_DIR)/sl_offline_pin.c \
	$(SL_SEC_SRC_DIR)/sl_ble_proto.c

MBEDTLS_SRCS := \
	$(MBEDTLS_LIB)/aes.c \
	$(MBEDTLS_LIB)/sha256.c \
	$(MBEDTLS_LIB)/md.c \
	$(MBEDTLS_LIB)/hkdf.c \
	$(MBEDTLS_LIB)/pkcs5.c \
	$(MBEDTLS_LIB)/platform.c \
	$(MBEDTLS_LIB)/platform_util.c \
	$(MBEDTLS_LIB)/constant_time.c

UNITY_SRC := unity/unity.c
MOCK_SRCS := mocks/sl_storage_mock.c
TEST_SRCS := test_sanity.c test_sl_crypto.c test_sl_storage_mock.c test_sl_offline_pin.c test_sl_ble_proto.c

BUILD_DIR := build
COV_DIR := $(BUILD_DIR)/cov

INCLUDES := -I$(SL_SEC_INC) -I$(MBEDTLS_INC) -Iunity -Imocks $(MBEDTLS_DEF)

STRICT_CFLAGS := -std=c11 -Wall -Wextra -Werror -Wpedantic -Wconversion -Wsign-conversion \
	-Wshadow -Wstrict-prototypes -Wmissing-prototypes -Wvla -Wundef -Wcast-qual -fno-common

SANITIZER_FLAGS := -fsanitize=address,undefined -g -O1
UNITY_CFLAGS := -std=c11 -Wall -Wextra -g -O1 $(SANITIZER_FLAGS)
MBEDTLS_CFLAGS := -std=c11 -g -O1 $(SANITIZER_FLAGS) -I$(MBEDTLS_INC) -I$(MBEDTLS_LIB) -Imocks $(MBEDTLS_DEF)
COV_CFLAGS := $(STRICT_CFLAGS) --coverage -g -O0
UNITY_COV_CFLAGS := -std=c11 -Wall -Wextra -g -O0
MBEDTLS_COV_CFLAGS := -std=c11 -g -O0 -I$(MBEDTLS_INC) -I$(MBEDTLS_LIB) -Imocks $(MBEDTLS_DEF)

SL_SEC_OBJS := $(patsubst $(SL_SEC_SRC_DIR)/%.c,$(BUILD_DIR)/sec_%.o,$(SL_SEC_SRCS))
MOCK_OBJS := $(patsubst mocks/%.c,$(BUILD_DIR)/mock_%.o,$(MOCK_SRCS))
MBEDTLS_OBJS := $(patsubst $(MBEDTLS_LIB)/%.c,$(BUILD_DIR)/mbedtls_%.o,$(MBEDTLS_SRCS))
TEST_BINS := $(patsubst %.c,$(BUILD_DIR)/%,$(TEST_SRCS))

.PHONY: all test misra coverage clean

all: test

$(BUILD_DIR):
	@mkdir -p $(BUILD_DIR)

$(COV_DIR):
	@mkdir -p $(COV_DIR)

$(BUILD_DIR)/unity.o: $(UNITY_SRC) | $(BUILD_DIR)
	$(CC) $(UNITY_CFLAGS) -Iunity -c $< -o $@

$(BUILD_DIR)/mbedtls_%.o: $(MBEDTLS_LIB)/%.c | $(BUILD_DIR)
	$(CC) $(MBEDTLS_CFLAGS) -c $< -o $@

$(BUILD_DIR)/sec_%.o: $(SL_SEC_SRC_DIR)/%.c | $(BUILD_DIR)
	$(CC) $(STRICT_CFLAGS) $(SANITIZER_FLAGS) $(INCLUDES) -c $< -o $@

$(BUILD_DIR)/mock_%.o: mocks/%.c | $(BUILD_DIR)
	$(CC) $(STRICT_CFLAGS) $(SANITIZER_FLAGS) $(INCLUDES) -c $< -o $@

$(BUILD_DIR)/test_%: test_%.c $(SL_SEC_OBJS) $(MOCK_OBJS) $(MBEDTLS_OBJS) $(BUILD_DIR)/unity.o | $(BUILD_DIR)
	$(CC) $(STRICT_CFLAGS) $(SANITIZER_FLAGS) $(INCLUDES) $< $(SL_SEC_OBJS) $(MOCK_OBJS) $(MBEDTLS_OBJS) $(BUILD_DIR)/unity.o -o $@

test: $(TEST_BINS)
	@for t in $(TEST_BINS); do \
		echo "=== Running $$t ==="; \
		./$$t || exit 1; \
	done

misra:
	$(CPPCHECK) --enable=all --std=c11 --inline-suppr --error-exitcode=1 \
		--addon=misra --suppress=missingIncludeSystem \
		--suppress=unusedFunction --suppress=checkersReport \
		--suppress=normalCheckLevelMaxBranches \
		--suppress=*:*mbedtls* --suppress=*:/home/khanh/.espressif/* \
		-I$(SL_SEC_INC) -I$(MBEDTLS_INC) -Imocks $(MBEDTLS_DEF) \
		-UESP_PLATFORM --max-configs=1 \
		$(SL_SEC_SRCS) $(SL_SEC_INC)/

coverage: | $(COV_DIR)
	$(CC) $(UNITY_COV_CFLAGS) -Iunity -c $(UNITY_SRC) -o $(COV_DIR)/unity.o
	@for src in $(MBEDTLS_SRCS); do \
		obj="$(COV_DIR)/mbedtls_$$(basename $$src .c).o"; \
		$(CC) $(MBEDTLS_COV_CFLAGS) -c $$src -o $$obj || exit 1; \
	done
	@for src in $(SL_SEC_SRCS); do \
		obj="$(COV_DIR)/sec_$$(basename $$src .c).o"; \
		$(CC) $(COV_CFLAGS) $(INCLUDES) -c $$src -o $$obj || exit 1; \
	done
	@for src in $(MOCK_SRCS); do \
		obj="$(COV_DIR)/mock_$$(basename $$src .c).o"; \
		$(CC) $(STRICT_CFLAGS) -g -O0 $(INCLUDES) -c $$src -o $$obj || exit 1; \
	done
	@for tsrc in $(TEST_SRCS); do \
		bin="$(COV_DIR)/$$(basename $$tsrc .c)"; \
		$(CC) $(STRICT_CFLAGS) -g -O0 $(INCLUDES) $$tsrc $(COV_DIR)/sec_*.o $(COV_DIR)/mock_*.o $(COV_DIR)/mbedtls_*.o $(COV_DIR)/unity.o --coverage -o $$bin || exit 1; \
		./$$bin || exit 1; \
	done
	@$(GCOV) -b -c -o $(COV_DIR) $(patsubst $(SL_SEC_SRC_DIR)/%.c,$(COV_DIR)/sec_%.gcno,$(SL_SEC_SRCS)) && mv -f *.gcov $(COV_DIR)/

clean:
	rm -rf $(BUILD_DIR) *.gcov
