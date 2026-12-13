#pragma once
#include <libssh2.h>
#include <stdbool.h>
#include <stdint.h>

// Keep OpenSSH types private to the native archive. Release each key after use.
typedef struct vvssh_key VVSSHKey;
VVSSHKey *vvssh_generate(const char *algorithm, const char *comment);
VVSSHKey *vvssh_read(const void *pem, size_t length, const char *passphrase,
                     bool importing, bool *locked);
void vvssh_free(VVSSHKey *key);
const char *vvssh_algorithm(const void *pem, size_t length);
// Free the public line with free(). Exported bytes are owned by the key.
char *vvssh_public(const VVSSHKey *key);
const uint8_t *vvssh_export(VVSSHKey *key, const char *passphrase, size_t *length);
int vvssh_authenticate(VVSSHKey *key, LIBSSH2_SESSION *session, const char *username,
                       const char *public_line);
