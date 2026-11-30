#pragma once
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

/* The layout the MetaScript struct `Pair` must have: C reads and writes it through this view,
   by field name and offset, while the emitted C names the type `corpusExportedPair`. */
struct corpusPairView { uint8_t tag; int64_t big; int32_t small; bool flag; };
_Static_assert(offsetof(struct corpusPairView, tag) == 0, "tag");
_Static_assert(offsetof(struct corpusPairView, big) == 8, "big");
_Static_assert(offsetof(struct corpusPairView, small) == 16, "small");
_Static_assert(offsetof(struct corpusPairView, flag) == 20, "flag");
_Static_assert(sizeof(struct corpusPairView) == 24, "size");

static inline int64_t corpusPairSizeC(void) { return (int64_t)sizeof(struct corpusPairView); }
static inline int64_t corpusPairSumC(const void* p) {
	const struct corpusPairView* v = (const struct corpusPairView*)p;
	return (int64_t)v->tag + v->big + v->small + (v->flag ? 1000 : 0);
}
static inline void corpusPairFillC(void* p, int32_t k) {
	struct corpusPairView* v = (struct corpusPairView*)p;
	v->tag = (uint8_t)k;
	v->big = (int64_t)k * 1000000007LL;
	v->small = -k;
	v->flag = (k & 1) != 0;
}
