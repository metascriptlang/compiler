#include "runtime/bigint/bigint.h"
#include "runtime/core/errorf.h"
#include "runtime/drc.h"
#include "runtime/core/system.h"

#include <stdlib.h>
#include <string.h>

const msTypeInfo msBigIntTypeInfo = { "bigint", false, NULL, NULL, 0, NULL };

msBigInt* msBigIntAlloc(int32_t length) {
	msBigInt* r = (msBigInt*)msAllocTyped(sizeof(msBigInt) + sizeof(uint64_t) * (size_t)length, &msBigIntTypeInfo);
	r->length = length;
	return r;
}

msBigInt* msBigIntClone(const msBigInt* a) {
	msBigInt* r = msBigIntAlloc(a->length);
	r->negative = a->negative;
	memcpy(r->digits, a->digits, sizeof(uint64_t) * (size_t)a->length);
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
