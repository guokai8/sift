/*
 * sift.h -- the C ABI of the Sift core.
 *
 * The Swift front end talks to the Rust core through this interface.
 *
 * Ownership:
 *   Every `char *` returned by this library is owned by the Rust side and
 *   stays valid until the next call into the library. The caller copies it
 *   into its own string immediately and never keeps the pointer.
 *
 * Threading:
 *   Every function is safe to call from any thread.
 *
 * Panics:
 *   No panic crosses this boundary. The entry point catches every unwind
 *   and answers with an error object instead.
 */

#ifndef SIFT_H
#define SIFT_H

#ifdef __cplusplus
extern "C" {
#endif

#include <stdint.h>

/* The opaque handle of the core. */
typedef struct DsEngine DsEngine;

/*
 * Opens the engine with its store at `path`.
 *
 * Returns NULL when the store cannot be opened. The handle must be freed
 * with ds_engine_free.
 *
 * `path` must be NULL or a NUL terminated string that stays valid for
 * the call.
 */
DsEngine *ds_engine_open(const char *path);

/*
 * The reason the last open of the engine failed.
 *
 * Returns NULL when the last open worked. The caller frees the string
 * with ds_string_free.
 */
char *ds_last_error(void);

/* Frees the engine. The handle must not be used afterwards. */
void ds_engine_free(DsEngine *engine);

/*
 * The version of the core, as a NUL terminated string.
 *
 * The caller frees it with ds_string_free.
 */
char *ds_version(void);

/*
 * Sends a command to the engine and returns the answer.
 *
 * The command and the answer are JSON. The answer is either the result
 * of the command or an object with an "error" key.
 *
 * The returned pointer is owned by the Rust side and stays valid until the
 * next call. The caller frees it with ds_string_free.
 */
char *ds_call(DsEngine *engine, const char *command);

/* Frees a string the core returned. */
void ds_string_free(char *text);

#ifdef __cplusplus
}
#endif

#endif /* SIFT_H */
