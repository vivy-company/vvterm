#pragma once
#include <libssh2.h>
#include <stdint.h>

// Private libssh2 APIs stay inside the pinned native build.
int vvssh_crypt(uint8_t *bytes, size_t length, const char *passphrase,
                const uint8_t *salt, size_t salt_len, uint32_t rounds);
size_t vvssh_public(const void *pem, size_t length, const char *passphrase,
                    uint8_t *out, size_t capacity);
int vvssh_composite_public(const uint8_t seeds[64], uint8_t public_key[1344]);
int vvssh_composite_auth(LIBSSH2_SESSION *session, const char *username,
                         const uint8_t *blob, size_t length, const uint8_t seeds[64]);
