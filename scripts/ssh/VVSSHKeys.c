#include "libssh2_priv.h"
#include "VVSSHKeys.h"
#include <openssl/core_names.h>
#include <openssl/evp.h>
#include <openssl/sha.h>

int vvssh_crypt(uint8_t *bytes, size_t length, const char *passphrase,
                const uint8_t *salt, size_t salt_len, uint32_t rounds)
{
    uint8_t material[48] = {0};
    int n = 0;
    EVP_CIPHER_CTX *ctx = EVP_CIPHER_CTX_new();
    // CTR uses the same operation in both directions.
    int ok = ctx && bytes && length && length <= INT_MAX && passphrase && salt &&
        rounds <= 1024 &&
        !ssh2_bcrypt_pbkdf(passphrase, strlen(passphrase), salt, salt_len,
                           material, sizeof(material), rounds) &&
        EVP_EncryptInit_ex(ctx, EVP_aes_256_ctr(), NULL, material, material + 32) == 1 &&
        EVP_EncryptUpdate(ctx, bytes, &n, bytes, (int)length) == 1 && n == (int)length;
    OPENSSL_cleanse(material, sizeof(material));
    EVP_CIPHER_CTX_free(ctx);
    return ok;
}

size_t vvssh_public(const void *pem, size_t length, const char *passphrase,
                    uint8_t *out, size_t capacity)
{
    if(!pem || !length || length > INT_MAX || !out)
        return 0;
    LIBSSH2_SESSION *session = libssh2_session_init();
    if(!session)
        return 0;
    char *method = NULL;
    unsigned char *pub = NULL;
    size_t len = 0;
    if(ssh2_pub_privkey(session, &method, &pub, &len, NULL, pem, length,
                        passphrase ? passphrase : "") || !pub || len > capacity)
        len = 0;
    else
        memcpy(out, pub, len);
    if(pub)
        libssh2_free(session, pub);
    if(method)
        libssh2_free(session, method);
    libssh2_session_free(session);
    return len;
}

static EVP_PKEY *ml_key(const uint8_t *seed)
{
    OSSL_PARAM params[] = {
        OSSL_PARAM_octet_string(OSSL_PKEY_PARAM_ML_DSA_SEED, (void *)seed, 32),
        OSSL_PARAM_END
    };
    EVP_PKEY *key = NULL;
    EVP_PKEY_CTX *ctx = EVP_PKEY_CTX_new_from_name(NULL, "ML-DSA-44", NULL);
    if(ctx && EVP_PKEY_fromdata_init(ctx) == 1 &&
       EVP_PKEY_fromdata(ctx, &key, EVP_PKEY_KEYPAIR, params) != 1) {
        EVP_PKEY_free(key);
        key = NULL;
    }
    EVP_PKEY_CTX_free(ctx);
    return key;
}

int vvssh_composite_public(const uint8_t seeds[64], uint8_t public_key[1344])
{
    EVP_PKEY *ml = ml_key(seeds);
    EVP_PKEY *ed = EVP_PKEY_new_raw_private_key(EVP_PKEY_ED25519, NULL, seeds + 32, 32);
    size_t m = 1312, e = 32;
    int ok = ml && ed &&
        EVP_PKEY_get_octet_string_param(ml, OSSL_PKEY_PARAM_PUB_KEY, public_key, m, &m) == 1 &&
        m == 1312 && EVP_PKEY_get_raw_public_key(ed, public_key + m, &e) == 1 && e == 32;
    EVP_PKEY_free(ml);
    EVP_PKEY_free(ed);
    return ok;
}

// OpenSSH 10.6 ssh-mldsa44-ed25519. Both signatures cover the same
// domain-separated digest, with an empty SSH application context.
static int composite_sign(LIBSSH2_SESSION *session, unsigned char **sig,
                          size_t *sig_len, const unsigned char *data,
                          size_t len, void **abstract)
{
    static const char label[] = "COMPSIG-MLDSA44-Ed25519-SHA512";
    static const char prefix[] = "CompositeAlgorithmSignatures2025";
    unsigned char input[sizeof(prefix) - 1 + sizeof(label) + SHA512_DIGEST_LENGTH];
    memcpy(input, prefix, sizeof(prefix) - 1);
    memcpy(input + sizeof(prefix) - 1, label, sizeof(label)); // includes zero context length
    if(!SHA512(data, len, input + sizeof(input) - SHA512_DIGEST_LENGTH))
        return LIBSSH2_ERROR_PUBLICKEY_UNVERIFIED;
    OSSL_PARAM params[] = {
        OSSL_PARAM_octet_string(OSSL_SIGNATURE_PARAM_CONTEXT_STRING, (void *)label, sizeof(label) - 1),
        OSSL_PARAM_END
    };
    const uint8_t *seeds = *abstract;
    EVP_PKEY *ml = ml_key(seeds);
    EVP_PKEY *ed = EVP_PKEY_new_raw_private_key(EVP_PKEY_ED25519, NULL, seeds + 32, 32);
    EVP_MD_CTX *ctx = EVP_MD_CTX_new();
    size_t m = 2420, e = 64;
    unsigned char *result = SSH2_ALLOC(session, m + e);
    int ok = ml && ed && ctx && result &&
        EVP_DigestSignInit_ex(ctx, NULL, NULL, NULL, NULL, ml, params) == 1 &&
        EVP_DigestSign(ctx, result, &m, input, sizeof(input)) == 1 && m == 2420 &&
        EVP_MD_CTX_reset(ctx) == 1 &&
        EVP_DigestSignInit(ctx, NULL, NULL, NULL, ed) == 1 &&
        EVP_DigestSign(ctx, result + m, &e, input, sizeof(input)) == 1 && e == 64;
    EVP_MD_CTX_free(ctx);
    EVP_PKEY_free(ml);
    EVP_PKEY_free(ed);
    if(!ok) {
        if(result)
            SSH2_FREE(session, result);
        return LIBSSH2_ERROR_PUBLICKEY_UNVERIFIED;
    }
    *sig = result;
    *sig_len = m + e;
    return 0;
}

int vvssh_composite_auth(LIBSSH2_SESSION *session, const char *username,
                         const uint8_t *blob, size_t length, const uint8_t seeds[64])
{
    void *context = (void *)seeds;
    return libssh2_userauth_publickey(session, username, blob, length, composite_sign, &context);
}
