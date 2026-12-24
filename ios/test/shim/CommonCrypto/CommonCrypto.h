// 測試用：把 CommonCrypto 對應到 OpenSSL
#include <openssl/hmac.h>
#include <openssl/sha.h>
#define CC_SHA256_DIGEST_LENGTH 32
#define CC_LONG size_t
#define CC_SHA256_CTX SHA256_CTX
#define CC_SHA256 SHA256
#define CC_SHA256_Init SHA256_Init
#define CC_SHA256_Update SHA256_Update
#define CC_SHA256_Final SHA256_Final
#define kCCHmacAlgSHA256 0
#define CCHmac(a, k, kl, m, ml, out) HMAC(EVP_sha256(), k, kl, m, ml, out, NULL)
