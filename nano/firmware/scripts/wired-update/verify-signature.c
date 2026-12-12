#include <dlfcn.h>
#include <stdio.h>
#include <string.h>

#ifndef CHIRP_LIBCRYPTO
#define CHIRP_LIBCRYPTO "libcrypto.so.1.1"
#endif

/* OpenSSL opaque types and the Ed25519 one-shot EVP API, available in the BSP. */
typedef struct evp_pkey_st EVP_PKEY;
typedef struct evp_md_ctx_st EVP_MD_CTX;
typedef struct evp_pkey_ctx_st EVP_PKEY_CTX;
typedef struct evp_md_st EVP_MD;
typedef struct engine_st ENGINE;

static size_t read_small(const char *path, unsigned char *buffer, size_t capacity) {
    FILE *file = fopen(path, "rb");
    if (!file) return 0;
    size_t size = fread(buffer, 1, capacity, file);
    if (ferror(file) || !feof(file)) size = 0;
    fclose(file);
    return size;
}

int main(int argc, char **argv) {
    if (argc != 4) return 2;
    unsigned char manifest[8193], signature[65];
    size_t bytes = read_small(argv[2], manifest, sizeof manifest);
    if (!bytes || manifest[bytes - 1] != '\n' ||
        memchr(manifest, 0, bytes) || memchr(manifest, '\r', bytes) ||
        read_small(argv[3], signature, sizeof signature) != 64) return 1;

    void *library = dlopen(CHIRP_LIBCRYPTO, RTLD_NOW | RTLD_LOCAL);
    if (!library) return 2;
    EVP_PKEY *(*read_key)(FILE *, EVP_PKEY **, int (*)(char *, int, int, void *), void *) =
        dlsym(library, "PEM_read_PUBKEY");
    EVP_MD_CTX *(*new_context)(void) = dlsym(library, "EVP_MD_CTX_new");
    void (*free_context)(EVP_MD_CTX *) = dlsym(library, "EVP_MD_CTX_free");
    void (*free_key)(EVP_PKEY *) = dlsym(library, "EVP_PKEY_free");
    int (*key_id)(const EVP_PKEY *) = dlsym(library, "EVP_PKEY_get_base_id");
    if (!key_id) key_id = dlsym(library, "EVP_PKEY_base_id");
    int (*nid)(const char *) = dlsym(library, "OBJ_sn2nid");
    int (*init)(EVP_MD_CTX *, EVP_PKEY_CTX **, const EVP_MD *, ENGINE *, EVP_PKEY *) =
        dlsym(library, "EVP_DigestVerifyInit");
    int (*verify)(EVP_MD_CTX *, const unsigned char *, size_t, const unsigned char *, size_t) =
        dlsym(library, "EVP_DigestVerify");
    if (!read_key || !new_context || !free_context || !free_key || !key_id || !nid || !init || !verify) {
        dlclose(library);
        return 2;
    }
    FILE *public_key = fopen(argv[1], "rb");
    EVP_PKEY *key = public_key ? read_key(public_key, NULL, NULL, NULL) : NULL;
    if (public_key) fclose(public_key);
    EVP_MD_CTX *context = new_context();
    const int ed25519 = nid("ED25519");
    int ok = ed25519 > 0 && key && key_id(key) == ed25519 && context &&
        init(context, NULL, NULL, NULL, key) == 1 &&
        verify(context, signature, 64, manifest, bytes) == 1;
    free_context(context);
    free_key(key);
    dlclose(library);
    return ok ? 0 : 1;
}
