// The completion pipeline owns at most two batches. Each batch crosses the
// libuv worker queue once, and preserves input order including failed opens.
#include <node_api.h>
#include <errno.h>
#include <dispatch/dispatch.h>
#include <fcntl.h>
#include <limits.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

enum { MAX_BATCH = 24, PARALLEL_OPENS = 4 };
struct open_batch {
    napi_async_work work;
    napi_deferred deferred;
    uint32_t count;
    char paths[MAX_BATCH][PATH_MAX];
    int32_t results[MAX_BATCH];
};

static void open_slice(void *data, size_t group) {
    struct open_batch *batch = data;
    for (uint32_t i = group; i < batch->count; i += PARALLEL_OPENS) {
        if (!batch->paths[i][0]) continue; // Already recorded a path error.
        int fd;
        do {
            fd = open(batch->paths[i], O_RDONLY | O_NONBLOCK | O_NOFOLLOW_ANY | O_CLOEXEC);
        } while (fd < 0 && errno == EINTR);
        batch->results[i] = fd < 0 ? -errno : fd;
    }
}

static void open_files(napi_env env, void *data) {
    (void)env;
    struct open_batch *batch = data;
    size_t groups = batch->count < PARALLEL_OPENS ? batch->count : PARALLEL_OPENS;
    dispatch_apply_f(groups, DISPATCH_APPLY_AUTO, batch, open_slice);
}

static void finish_open(napi_env env, napi_status status, void *data) {
    struct open_batch *batch = data;
    napi_value storage, result;
    void *descriptors;
    const size_t bytes = batch->count * sizeof(batch->results[0]);
    if (env && status == napi_ok &&
        napi_create_arraybuffer(env, bytes, &descriptors, &storage) == napi_ok &&
        napi_create_typedarray(env, napi_int32_array, batch->count, storage, 0, &result) == napi_ok) {
        memcpy(descriptors, batch->results, bytes);
        if (napi_resolve_deferred(env, batch->deferred, result) == napi_ok) {
            // The JS pipeline now owns every successful descriptor.
            napi_delete_async_work(env, batch->work);
            free(batch);
            return;
        }
    }
    for (uint32_t i = 0; i < batch->count; i++) {
        if (batch->results[i] >= 0) close(batch->results[i]);
    }
    if (env) {
        napi_value message, error;
        if (napi_create_string_utf8(env, "Could not deliver opened Markdown files", NAPI_AUTO_LENGTH, &message) == napi_ok &&
            napi_create_error(env, NULL, message, &error) == napi_ok) napi_reject_deferred(env, batch->deferred, error);
        napi_delete_async_work(env, batch->work);
    }
    free(batch);
}

napi_value open_header_batch(napi_env env, napi_callback_info cb) {
    size_t argc = 1;
    napi_value paths, resource, promise = NULL;
    uint32_t count;
    if (napi_get_cb_info(env, cb, &argc, &paths, NULL, NULL) != napi_ok || argc != 1 ||
        napi_get_array_length(env, paths, &count) != napi_ok || count == 0 || count > MAX_BATCH) {
        napi_throw_type_error(env, NULL, "Expected one to 24 Markdown paths");
        return NULL;
    }
    struct open_batch *batch = calloc(1, sizeof(*batch));
    if (!batch) {
        napi_throw_error(env, NULL, "Could not allocate Markdown open batch");
        return NULL;
    }
    batch->count = count;
    for (uint32_t i = 0; i < count; i++) {
        napi_value path;
        size_t length, copied;
        if (napi_get_element(env, paths, i, &path) != napi_ok ||
            napi_get_value_string_utf8(env, path, NULL, 0, &length) != napi_ok) goto invalid;
        batch->results[i] = -ENAMETOOLONG;
        if (length >= PATH_MAX) continue;
        if (!length || napi_get_value_string_utf8(env, path, batch->paths[i], PATH_MAX, &copied) != napi_ok ||
            copied != length || memchr(batch->paths[i], 0, copied)) goto invalid;
        batch->results[i] = -ECANCELED;
    }
    if (napi_create_string_utf8(env, "RepoPress open Markdown batch", NAPI_AUTO_LENGTH, &resource) != napi_ok ||
        napi_create_async_work(env, NULL, resource, open_files, finish_open, batch, &batch->work) != napi_ok ||
        napi_create_promise(env, &batch->deferred, &promise) != napi_ok ||
        napi_queue_async_work(env, batch->work) != napi_ok) {
        if (batch->work) napi_delete_async_work(env, batch->work);
        if (batch->deferred) {
            napi_value message, error;
            if (napi_create_string_utf8(env, "Could not queue Markdown open batch", NAPI_AUTO_LENGTH, &message) == napi_ok &&
                napi_create_error(env, NULL, message, &error) == napi_ok) {
                napi_reject_deferred(env, batch->deferred, error);
            }
            free(batch);
            return promise;
        }
        free(batch);
        napi_throw_error(env, NULL, "Could not queue Markdown open batch");
        return NULL;
    }
    return promise;

invalid:
    free(batch);
    napi_throw_type_error(env, NULL, "Expected valid Markdown paths");
    return NULL;
}
