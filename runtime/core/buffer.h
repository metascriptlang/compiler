#ifndef MS_BUFFER_H
#define MS_BUFFER_H

#include "runtime/core/array.h"

/* A fresh byte array holding a copy of C bytes: std/core/buffer/fromC.cms defines it, and a module whose kept C calls it imports that file. */
msUint8Array msBufferFrom(const uint8_t* data, int64_t len);

#endif
