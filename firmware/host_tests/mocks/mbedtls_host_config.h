/**
 * @file mbedtls_host_config.h
 * @brief Minimal mbedTLS 3.x configuration for SmartLock host unit tests.
 *
 * @note Enables only the software cryptographic primitives used by `sl_crypto`
 *       on host x86_64/Linux builds (AES-CBC, SHA-256, MD, HKDF, PKCS5, Platform).
 */

#ifndef MBEDTLS_HOST_CONFIG_H
#define MBEDTLS_HOST_CONFIG_H

/** Enable AES symmetric block cipher support. */
#define MBEDTLS_AES_C

/** Enable CBC block cipher mode (used for AES-128-CBC). */
#define MBEDTLS_CIPHER_MODE_CBC

/** Enable SHA-256 cryptographic hash support. */
#define MBEDTLS_SHA256_C

/** Enable generic message digest and HMAC abstraction layer. */
#define MBEDTLS_MD_C

/** Enable RFC 5869 HKDF key derivation support. */
#define MBEDTLS_HKDF_C

/** Enable PKCS#5 PBKDF2-HMAC key derivation support. */
#define MBEDTLS_PKCS5_C

/** Enable mbedTLS platform abstraction and portable buffer zeroization. */
#define MBEDTLS_PLATFORM_C

#endif /* MBEDTLS_HOST_CONFIG_H */
