#include "runtime/bigint/bigint.h"
#include "runtime/core/errorf.h"
#include "runtime/drc.h"
#include "runtime/core/system.h"
#include "mbedtls/private/bignum.h"

#include <stdlib.h>

static void msBigIntDestroy(void* p) {
	mbedtls_mpi_free(&((msBigInt*)p)->v);
}

const msTypeInfo msBigIntTypeInfo = { "bigint", false, NULL, msBigIntDestroy, 0, NULL };

msBigInt* msBigIntNew(void) {
	msBigInt* r = (msBigInt*)msAllocTyped(sizeof(msBigInt), &msBigIntTypeInfo);
	mbedtls_mpi_init(&r->v);
	return r;
}

msBigInt* msBigIntClone(const msBigInt* a) {
	msBigInt* r = msBigIntNew();
	if (mbedtls_mpi_copy(&r->v, &a->v) != 0) msRaiseOutOfMemory();
	return r;
}

_Noreturn void msBigIntFail(msString message) {
	msErrorf("BigInt: %.*s\n", (int)msStrLen(message), msStrData(&message));
	abort();
}

_Noreturn void msBigIntRangeFail(msString value, int64_t lo, int64_t hi) {
	msErrorf("Error: value %.*s not in range %lld .. %lld\n", (int)msStrLen(value), msStrData(&value),
		(long long)lo, (long long)hi);
	if (msFatalTrap != NULL) msFatalTrap();
	exit(1);
}
