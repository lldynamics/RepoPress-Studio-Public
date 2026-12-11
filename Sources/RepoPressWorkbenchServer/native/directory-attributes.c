// Darwin packs getattrlistbulk fields on four-byte boundaries, including timespecs.
#include <node_api.h>
#include <errno.h>
#include <stddef.h>
#include <stdint.h>
#include <string.h>
#include <sys/attr.h>
#include <sys/stat.h>
#include <sys/vnode.h>
#include <unistd.h>

#define COMMON_FIELDS (ATTR_CMN_NAME | ATTR_CMN_DEVID | ATTR_CMN_OBJTYPE | ATTR_CMN_MODTIME | \
                       ATTR_CMN_CHGTIME | ATTR_CMN_ACCESSMASK | ATTR_CMN_FILEID)
#define FILE_FIELDS (ATTR_FILE_LINKCOUNT | ATTR_FILE_DATALENGTH)
#define NAPI(call) do { if ((call) != napi_ok) { \
    napi_throw_error(env, NULL, "Could not create directory attributes"); return NULL; \
} } while (0)

#pragma pack(push, 4)
struct file_record {
    uint32_t length;
    attribute_set_t returned;
    uint32_t error;
    attrreference_t name;
    dev_t dev;
    fsobj_type_t type;
    struct timespec mtime, ctime;
    uint32_t access;
    uint64_t ino;
    uint32_t links;
    off_t size;
};
#pragma pack(pop)

// Deliberately fall back to lstat for dates outside the packed signed-nanosecond range.
static int nanoseconds(struct timespec ts, int64_t *result) {
    int64_t seconds;
    return ts.tv_nsec >= 0 && ts.tv_nsec < 1000000000 &&
        !__builtin_mul_overflow(ts.tv_sec, INT64_C(1000000000), &seconds) &&
        !__builtin_add_overflow(seconds, ts.tv_nsec, result);
}

// Each call returns one bounded chunk: [names, words]. A name is absent when its
// entry needs the ordinary path lookup. Null requests fallback, zero names means EOF.
static napi_value read_chunk(napi_env env, napi_callback_info cb) {
    size_t argc = 1;
    napi_value arg, fallback, names, storage, words, pair;
    int32_t fd;
    NAPI(napi_get_cb_info(env, cb, &argc, &arg, NULL, NULL));
    if (argc != 1 || napi_get_value_int32(env, arg, &fd) != napi_ok) {
        napi_throw_type_error(env, NULL, "Expected a directory descriptor");
        return NULL;
    }
    NAPI(napi_get_null(env, &fallback));
    struct attrlist request = {
        .bitmapcount = ATTR_BIT_MAP_COUNT,
        .commonattr = ATTR_CMN_RETURNED_ATTRS | ATTR_CMN_ERROR | COMMON_FIELDS,
        .fileattr = FILE_FIELDS
    };
    _Alignas(8) unsigned char buffer[32768];
    int count;
    do {
        count = getattrlistbulk(fd, &request, buffer, sizeof(buffer), FSOPT_PACK_INVAL_ATTRS);
    } while (count < 0 && errno == EINTR);
    if (count < 0 || (size_t)count > sizeof(buffer) / sizeof(uint32_t)) return fallback;

    uint64_t *data;
    const size_t stride = 7; // dev, ino, mode, links, size, mtimeNs, ctimeNs
    NAPI(napi_create_array_with_length(env, count, &names));
    NAPI(napi_create_arraybuffer(env, (size_t)count * stride * sizeof(*data), (void **)&data, &storage));
    size_t offset = 0;
    for (int i = 0; i < count; i++) {
        uint32_t length;
        if (sizeof(buffer) - offset < sizeof(length)) return fallback;
        const unsigned char *entry = buffer + offset;
        memcpy(&length, entry, sizeof(length));
        if (length < sizeof(length) || length > sizeof(buffer) - offset) return fallback;
        offset += length;
        if (length < sizeof(struct file_record)) continue;
        struct file_record r;
        memcpy(&r, entry, sizeof(r));
        if (r.error || (r.returned.commonattr & COMMON_FIELDS) != COMMON_FIELDS ||
            r.type != VREG || (r.returned.fileattr & FILE_FIELDS) != FILE_FIELDS) continue;
        const int64_t name_at = (int64_t)offsetof(struct file_record, name) + r.name.attr_dataoffset;
        const uint32_t n = r.name.attr_length;
        if (name_at < (int64_t)sizeof(r) || name_at > length || n < 2 || n > length - name_at ||
            entry[name_at + n - 1] != 0 || memchr(entry + name_at, 0, n - 1)) return fallback;
        int64_t mtime, ctime;
        if (!nanoseconds(r.mtime, &mtime) || !nanoseconds(r.ctime, &ctime)) continue;
        uint64_t *row = data + i * stride;
        row[0] = (uint64_t)r.dev;
        row[1] = r.ino;
        row[2] = S_IFREG | (r.access & 07777);
        row[3] = r.links;
        row[4] = (uint64_t)r.size;
        row[5] = (uint64_t)mtime;
        row[6] = (uint64_t)ctime;
        napi_value name;
        NAPI(napi_create_string_utf8(env, (const char *)entry + name_at, n - 1, &name));
        NAPI(napi_set_element(env, names, i, name));
    }
    NAPI(napi_create_typedarray(env, napi_biguint64_array, count * stride, storage, 0, &words));
    NAPI(napi_create_array_with_length(env, 2, &pair));
    NAPI(napi_set_element(env, pair, 0, names));
    NAPI(napi_set_element(env, pair, 1, words));
    return pair;
}

napi_value open_header_batch(napi_env env, napi_callback_info cb);
napi_value read_checked_header(napi_env env, napi_callback_info cb);

NAPI_MODULE_INIT() {
    (void)exports;
    napi_value fn;
    NAPI(napi_create_function(env, "readChunk", NAPI_AUTO_LENGTH, read_chunk, NULL, &fn));
    napi_value open;
    NAPI(napi_create_function(env, "openBatch", NAPI_AUTO_LENGTH, open_header_batch, NULL, &open));
    NAPI(napi_set_named_property(env, fn, "openBatch", open));
    napi_value header;
    NAPI(napi_create_function(env, "readHeader", NAPI_AUTO_LENGTH, read_checked_header, NULL, &header));
    NAPI(napi_set_named_property(env, fn, "readHeader", header));
    return fn;
}
