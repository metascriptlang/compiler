#ifndef MS_RAISER_BRIDGE_H
#define MS_RAISER_BRIDGE_H

#include <stdint.h>
#include <string.h>

/* The ABI between the Raiser and a native module's generated bridges. A bridge reads its arguments
   from args[] and writes its result to *result, each a 64-bit word: an integer, the bits of a double,
   or the address of a NUL-terminated string valid until the bridge returns. sig names the classes, the
   arguments' then ':' and the result's: i integer or bool, f float, s C string (argument only), v none. */
typedef void (*MsRaiserBridgeFn)(const int64_t* args, int64_t* result);

typedef struct MsRaiserBridge {
	const char* name;
	const char* sig;
	MsRaiserBridgeFn fn;
} MsRaiserBridge;

#if defined(_WIN32)
#define MS_RAISER_BRIDGE_EXPORT __declspec(dllexport)
#else
#define MS_RAISER_BRIDGE_EXPORT __attribute__((visibility("default")))
#endif

static inline double msRaiserBridgeF64(int64_t bits) { double d; memcpy(&d, &bits, sizeof d); return d; }
static inline int64_t msRaiserBridgeBits(double d) { int64_t bits; memcpy(&bits, &d, sizeof bits); return bits; }

#endif
