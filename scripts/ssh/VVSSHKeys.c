#include "includes.h"
#include "log.h"
#include "sshbuf.h"
#include "ssherr.h"
#include "sshkey.h"
#include "VVSSHKeys.h"

#include <stdlib.h>
#include <string.h>

// OpenSSH logging is process-wide. Return errors to the caller and keep key
// material and library diagnostics out of system logs.
void sshlog(const char *file, const char *function, int line, int show_function,
            LogLevel level, const char *suffix, const char *format, ...) {}

// The upstream allocator requires a non-returning handler for fatal errors.
void sshfatal(const char *file, const char *function, int line, int show_function,
              LogLevel level, const char *suffix, const char *format, ...)
{
    abort();
}

struct vvssh_key {
    struct sshkey *value;
    char *comment;
    struct sshbuf *output;
};

void vvssh_free(VVSSHKey *key)
{
    if (!key)
        return;
    sshkey_free(key->value);
    sshbuf_free(key->output);
    free(key->comment);
    free(key);
}

VVSSHKey *vvssh_generate(const char *algorithm, const char *comment)
{
    int type = sshkey_type_from_name(algorithm);
    if (type != KEY_MLDSA44_ED25519 && type != KEY_ED25519 && type != KEY_RSA)
        return NULL;
    VVSSHKey *key = calloc(1, sizeof(*key));
    if (!key || !(key->comment = strdup(comment)) ||
        sshkey_generate(type, type == KEY_RSA ? 4096 : 0, &key->value) != 0) {
        vvssh_free(key);
        return NULL;
    }
    return key;
}

// The public fields in a file can agree even when the private seed is wrong.
// Prove the pair matches without accessing algorithm-specific key fields.
static bool valid_pair(struct sshkey *key)
{
    unsigned char challenge[32], *signature = NULL;
    size_t length = 0;
    const char *algorithm = key->type == KEY_RSA ? "rsa-sha2-512" : sshkey_ssh_name(key);
    arc4random_buf(challenge, sizeof(challenge));
    bool valid = sshkey_sign(key, &signature, &length, challenge, sizeof(challenge),
                             algorithm, NULL, NULL, 0) == 0 &&
                 sshkey_verify(key, signature, length, challenge, sizeof(challenge),
                               algorithm, 0, NULL) == 0;
    free(signature);
    return valid;
}

VVSSHKey *vvssh_read(const void *pem, size_t length, const char *passphrase,
                     bool importing, bool *locked)
{
    struct sshbuf *file = sshbuf_from(pem, length);
    VVSSHKey *key = calloc(1, sizeof(*key));
    if (locked)
        *locked = false;
    if (!file || !key)
        goto fail;
    // Both OpenSSH and PEM readers accept extra passwords for plaintext keys.
    // Older saved credentials may have one, but new imports must be accurate.
    if (importing && *passphrase && sshkey_parse_private_fileblob(file, "", NULL, NULL) == 0)
        goto fail;
    int result = sshkey_parse_private_fileblob(file, passphrase, &key->value, &key->comment);
    if (locked)
        *locked = result == SSH_ERR_KEY_WRONG_PASSPHRASE;
    if (result != 0 || sshkey_is_cert(key->value) || !valid_pair(key->value))
        goto fail;
    sshbuf_free(file);
    return key;
fail:
    sshbuf_free(file);
    vvssh_free(key);
    return NULL;
}

const char *vvssh_algorithm(const void *pem, size_t length)
{
    struct sshbuf *file = sshbuf_from(pem, length);
    struct sshkey *key = NULL;
    const char *name = NULL;
    if (file && sshkey_parse_pubkey_from_private_fileblob_type(file, KEY_UNSPEC, &key) == 0)
        name = sshkey_ssh_name(key); // Static OpenSSH algorithm table.
    sshkey_free(key);
    sshbuf_free(file);
    return name;
}

char *vvssh_public(const VVSSHKey *key)
{
    struct sshbuf *text = sshbuf_new();
    char *line = NULL;
    if (text && sshkey_format_text(key->value, text) == 0)
        line = sshbuf_dup_string(text);
    sshbuf_free(text);
    return line;
}

const uint8_t *vvssh_export(VVSSHKey *key, const char *passphrase, size_t *length)
{
    sshbuf_free(key->output);
    key->output = sshbuf_new();
    if (!key->output || sshkey_private_to_fileblob(key->value, key->output, passphrase,
            key->comment ? key->comment : "", SSHKEY_PRIVATE_OPENSSH, "aes256-ctr", 24) != 0)
        return NULL;
    *length = sshbuf_len(key->output);
    return sshbuf_ptr(key->output);
}

// libssh2 negotiates the algorithm (including RSA SHA-2) and supplies the
// RFC 4252 section 7 request. It needs only the signature string contents.
static int sign_request(LIBSSH2_SESSION *session, unsigned char **signature, size_t *length,
                        const unsigned char *data, size_t count, void **context)
{
    struct sshbuf *request = sshbuf_from(data, count), *signed_data = NULL;
    unsigned char *encoded = NULL, *raw = NULL;
    char *method = NULL;
    const char *algorithm;
    size_t size = 0;
    uint8_t message, signing;
    int result = LIBSSH2_ERROR_PUBLICKEY_UNVERIFIED;
    if (!request || sshbuf_skip_string(request) != 0 || // session ID
        sshbuf_get_u8(request, &message) != 0 || message != 50 ||
        sshbuf_skip_string(request) != 0 || // username
        sshbuf_skip_string(request) != 0 || // service
        sshbuf_skip_string(request) != 0 || // publickey
        sshbuf_get_u8(request, &signing) != 0 || signing != 1 ||
        sshbuf_get_cstring(request, &method, NULL) != 0 ||
        !(algorithm = sshkey_sigalg_by_name(method)) ||
        sshkey_sign(*context, &encoded, &size, data, count, algorithm, NULL, NULL, 0) != 0 ||
        sshkey_check_sigtype(encoded, size, method) != 0 ||
        !(signed_data = sshbuf_from(encoded, size)) || sshbuf_skip_string(signed_data) != 0 ||
        sshbuf_get_string(signed_data, &raw, length) != 0 || sshbuf_len(signed_data) != 0)
        goto done;
    *signature = raw; // VVTerm sessions use libssh2's default malloc/free.
    raw = NULL;
    result = 0;
done:
    free(raw);
    free(encoded);
    free(method);
    sshbuf_free(signed_data);
    sshbuf_free(request);
    return result;
}

int vvssh_authenticate(VVSSHKey *key, LIBSSH2_SESSION *session, const char *username,
                       const char *public_line)
{
    struct sshkey *identity = NULL;
    unsigned char *blob = NULL;
    char *copy = NULL, *cursor;
    size_t length = 0;
    void *context = key->value;
    int result = LIBSSH2_ERROR_PUBLICKEY_UNVERIFIED;
    if (public_line && *public_line) {
        cursor = copy = strdup(public_line);
        identity = sshkey_new(KEY_UNSPEC);
        if (!copy || !identity || sshkey_read(identity, &cursor) != 0 ||
            !sshkey_equal_public(identity, key->value))
            goto done;
    }
    if (sshkey_to_blob(identity ? identity : key->value, &blob, &length) == 0)
        result = libssh2_userauth_publickey(session, username, blob, length, sign_request, &context);
done:
    free(copy);
    free(blob);
    sshkey_free(identity);
    return result;
}
