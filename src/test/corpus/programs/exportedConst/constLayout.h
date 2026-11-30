#pragma once
#include <stddef.h>
#include <stdint.h>

/* The C view of the table MetaScript defines: the const definition carries this exported name and this
   header's own type, as runtime headers declare a table a .c file defines. */
typedef int32_t (*corpusHook)(int32_t);
typedef struct corpusInfo { int32_t weight; corpusHook hook; corpusHook other; int64_t big; } corpusInfo;
extern const corpusInfo corpusInfoTable;

static inline int32_t corpusInfoCallC(int32_t x) { return corpusInfoTable.weight + corpusInfoTable.hook(x); }
static inline int32_t corpusInfoOtherC(int32_t x) { return corpusInfoTable.other(x); }
static inline int64_t corpusInfoBigC(void) { return corpusInfoTable.big; }
