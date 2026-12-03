/*
 * SiftCore.h -- the C interface of the Sift core.
 *
 * The Rust core is compiled into a static library. This target exposes its
 * header to Swift through a module map, so that the Swift sources can call
 * the `ds_*` functions directly.
 *
 * The core's header lives in the Rust crate, and is included from here so
 * that there is only one copy of the declarations.
 */

#ifndef SIFT_CORE_H
#define SIFT_CORE_H

#include "../../../../core/include/sift.h"

#endif /* SIFT_CORE_H */
