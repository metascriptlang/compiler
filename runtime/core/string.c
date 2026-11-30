/*
 * MetaScript String Runtime — Implementation
 * Following the standard reference string patterns.
 */

#include "runtime/core/system.h"

/* ===== Single-Char Interning Table (zero-alloc s[i]) ===== */

#define MS_CHAR_CAP (MS_STRLIT_FLAG | MS_ASCII_CHECKED | MS_ASCII_FLAG | 1)
#define MS_CP(c) { MS_CHAR_CAP, { (char)(c), '\0' } }
#define MS_CP_ROW(b) MS_CP(b), MS_CP((b)+1), MS_CP((b)+2), MS_CP((b)+3), \
	MS_CP((b)+4), MS_CP((b)+5), MS_CP((b)+6), MS_CP((b)+7)

const msCharPayload msCharPayloads[128] = {
	MS_CP_ROW(0),   MS_CP_ROW(8),   MS_CP_ROW(16),  MS_CP_ROW(24),
	MS_CP_ROW(32),  MS_CP_ROW(40),  MS_CP_ROW(48),  MS_CP_ROW(56),
	MS_CP_ROW(64),  MS_CP_ROW(72),  MS_CP_ROW(80),  MS_CP_ROW(88),
	MS_CP_ROW(96),  MS_CP_ROW(104), MS_CP_ROW(112), MS_CP_ROW(120)
};

#define MS_CHAR_LIT_DEF(c) const msCharPayload msCharLit##c = MS_CP(c);
MS_CHAR_LITS(MS_CHAR_LIT_DEF)
#undef MS_CHAR_LIT_DEF
