#ifndef MS_BUFFER_H
#define MS_BUFFER_H

#include "runtime/core/array.h"
#include <string.h>

/* A fresh byte array holding a copy of C bytes, returned by value as extern C functions return a uint8[]. A std function returns a uint8[] as a boxed cell pointer, so this has no std spelling. */
static inline msUint8Array msBufferFrom(const uint8_t* data, int64_t len) {
	if (len <= 0) return MS_EMPTY_UINT8_ARRAY;
	msUint8Payload* p = (msUint8Payload*)msMemAlloc(sizeof(msUint8Payload) + (size_t)len);
	p->cap = len;
	memcpy(p->data, data, (size_t)len);
	return (msUint8Array){len, p};
}

#endif
