/**
 * MetaScript File System Runtime — Platform-Agnostic Interface
 *
 * Only irreducible C: syscall wrappers that MetaScript cannot express.
 * Higher-level logic (isFile, isDir, exists, copyFile, etc.) lives in
 * pure MetaScript (.cms / .ms) using bitwise ops on stat mode bits.
 *
 * Design:
 *   - All paths are msString (UTF-8, not null-terminated internally)
 *   - msStringToCString() used at boundaries for syscalls
 *   - Errors return empty string / 0.0 / -1.0 (no exceptions at C level)
 *   - Binary mode ("rb"/"wb") always — no line-ending translation
 *
 * The rest of std/fs is MetaScript (std/fs/*.cms); only msFsCloneFile stays C, in runtime/fs/posix.c.
 */

#ifndef MS_STD_FS_H
#define MS_STD_FS_H

#include <stdint.h>
#include "runtime/core/system.h"

#ifdef __cplusplus
extern "C" {
#endif

#ifndef _WIN32
int32_t msFsCloneFile(const char* src, const char* dst, int32_t exclusive);
#endif

#ifdef __cplusplus
}
#endif

#endif /* MS_STD_FS_H */
