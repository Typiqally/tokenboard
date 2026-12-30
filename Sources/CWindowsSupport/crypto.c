#include "internal.h"

#include <bcrypt.h>

struct tokenboard_sha256 {
    BCRYPT_HASH_HANDLE handle;
};

static tokenboard_sha256 *wrap(BCRYPT_HASH_HANDLE handle) {
    tokenboard_sha256 *hash = malloc(sizeof *hash);
    if (hash) {
        hash->handle = handle;
    } else {
        BCryptDestroyHash(handle);
    }
    return hash;
}

tokenboard_sha256 *tokenboard_sha256_create(void) {
    BCRYPT_HASH_HANDLE handle;
    if (BCryptCreateHash(BCRYPT_SHA256_ALG_HANDLE, &handle, NULL, 0, NULL, 0, 0) < 0) return NULL;
    return wrap(handle);
}

tokenboard_sha256 *tokenboard_sha256_copy(tokenboard_sha256 *hash) {
    BCRYPT_HASH_HANDLE handle;
    if (BCryptDuplicateHash(hash->handle, &handle, NULL, 0, 0) < 0) return NULL;
    return wrap(handle);
}

int tokenboard_sha256_update(tokenboard_sha256 *hash, const void *bytes, size_t count) {
    const UCHAR *next = bytes;
    while (count) {
        ULONG part = count > MAXLONG ? MAXLONG : (ULONG)count;
        if (BCryptHashData(hash->handle, (PUCHAR)next, part, 0) < 0) return -1;
        next += part;
        count -= part;
    }
    return 0;
}

int tokenboard_sha256_finish(tokenboard_sha256 *hash, uint8_t digest[32]) {
    return BCryptFinishHash(hash->handle, digest, 32, 0) < 0 ? -1 : 0;
}

void tokenboard_sha256_free(tokenboard_sha256 *hash) {
    BCryptDestroyHash(hash->handle);
    free(hash);
}

int tokenboard_random(void *buffer, size_t count) {
    return BCryptGenRandom(NULL, buffer, (ULONG)count, BCRYPT_USE_SYSTEM_PREFERRED_RNG);
}
