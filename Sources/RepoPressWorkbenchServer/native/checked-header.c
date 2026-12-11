// Read into the caller's reusable buffer only after checking the pinned file
// against its directory record. Recheck the descriptor before returning bytes.
#include <node_api.h>
#include <errno.h>
#include <stdint.h>
#include <sys/stat.h>
#include <unistd.h>

static int same_time(struct timespec ts, uint64_t packed) {
    int64_t seconds, nanos;
    return !__builtin_mul_overflow(ts.tv_sec, INT64_C(1000000000), &seconds) &&
        !__builtin_add_overflow(seconds, ts.tv_nsec, &nanos) && (uint64_t)nanos == packed;
}

static int matches(int fd, const uint64_t *row) {
    struct stat s;
    int status;
    do { status = fstat(fd, &s); } while (status < 0 && errno == EINTR);
    if (status < 0) return -errno;
    return S_ISREG(s.st_mode) && s.st_nlink == 1 && (uint64_t)s.st_dev == row[0] &&
        s.st_ino == row[1] && s.st_mode == row[2] && s.st_nlink == row[3] &&
        (uint64_t)s.st_size == row[4] && same_time(s.st_mtimespec, row[5]) && same_time(s.st_ctimespec, row[6]);
}

napi_value read_checked_header(napi_env env, napi_callback_info cb) {
    size_t argc = 4, words, offset, capacity;
    napi_value args[4], backing, out;
    napi_typedarray_type type;
    void *data, *bytes;
    int32_t fd;
    uint32_t at;
    if (napi_get_cb_info(env, cb, &argc, args, NULL, NULL) != napi_ok || argc != 4 ||
        napi_get_value_int32(env, args[0], &fd) != napi_ok ||
        napi_get_typedarray_info(env, args[1], &type, &words, &data, &backing, &offset) != napi_ok ||
        type != napi_biguint64_array || napi_get_value_uint32(env, args[2], &at) != napi_ok ||
        words < 7 || at > words - 7 || !data ||
        napi_get_buffer_info(env, args[3], &bytes, &capacity) != napi_ok || capacity > INT32_MAX || (capacity && !bytes)) {
        napi_throw_type_error(env, NULL, "Invalid Markdown header buffer or fingerprint");
        return NULL;
    }
    const uint64_t *row = (const uint64_t *)data + at;
    const size_t length = row[4] < capacity ? (size_t)row[4] : capacity;
    int status = matches(fd, row);
    size_t received = 0;
    if (status == 1) {
        while (received < length) {
            ssize_t n = pread(fd, (char *)bytes + received, length - received, (off_t)received);
            if (n < 0 && errno == EINTR) continue;
            if (n <= 0) { status = n < 0 ? -errno : 0; break; }
            received += (size_t)n;
        }
        if (status == 1) status = matches(fd, row);
    }
    // A changed file must restart ranking. Preserve real I/O errors for the caller.
    napi_status result = status == 0 ? napi_get_null(env, &out) :
        napi_create_int32(env, status == 1 ? (int32_t)received : status, &out);
    if (result != napi_ok) {
        napi_throw_error(env, NULL, "Could not return Markdown header length");
        return NULL;
    }
    return out;
}
