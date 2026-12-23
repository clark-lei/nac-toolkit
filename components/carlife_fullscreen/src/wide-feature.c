#include <dlfcn.h>
#include <stdbool.h>
#include <stdint.h>
#include <unistd.h>

struct Feature {
    void *string_data;
    int32_t value;
};
struct FeatureList {
    uint32_t count;
    struct Feature entries[17];
};

typedef uint32_t (*Encode)(void *, const struct FeatureList *, unsigned char *, uint32_t *, uint32_t);
typedef void (*StringInit)(void **, const char *, const void *);
typedef void (*StringDestroy)(void **);

#define ENCODE_SYMBOL "_ZN7connsvc7carlife9transport10PkgEncoder22encodeCmdFeatureConfigERKNS0_3svc17FeatureConfigListEPhRjj"
uint32_t encode_wide(void *encoder, const struct FeatureList *original,
                 unsigned char *out, uint32_t *size, uint32_t capacity) __asm__(ENCODE_SYMBOL);

uint32_t encode_wide(void *encoder, const struct FeatureList *original,
                 unsigned char *out, uint32_t *size, uint32_t capacity)
{
    Encode encode = (Encode)dlsym(RTLD_NEXT, ENCODE_SYMBOL);
    if (!encode) { if (size) *size = 0; return 1; }
    StringInit init = (StringInit)dlsym(RTLD_NEXT, "_ZNSsC1EPKcRKSaIcE");
    StringDestroy destroy = (StringDestroy)dlsym(RTLD_NEXT, "_ZNSsD1Ev");
    if (!original || original->count != 7 || capacity < 256 || !init || !destroy)
        return encode(encoder, original, out, size, capacity);

    struct FeatureList extended;
    extended.count = original->count;
    for (uint32_t i = 0; i < extended.count; ++i)
        extended.entries[i] = original->entries[i];

    char allocator = 0;
    struct Feature *added = &extended.entries[extended.count++];
    init(&added->string_data, "DISABLE_RESOLUTION_OPTION", &allocator);
    added->value = 1;
    uint32_t result = encode(encoder, &extended, out, size, capacity);
    destroy(&added->string_data);
    if (!size || !*size)
        return encode(encoder, original, out, size, capacity);
    return result;
}
