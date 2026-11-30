#pragma once
#include <stddef.h>
#include <stdint.h>

/* The C view of the table MetaScript defines: the const definition carries this exported name and this
   header's own type, as runtime headers declare a table a .c file defines. */
#define corpusFlagA 0x10
#define corpusFlagB 0x01
typedef int32_t (*corpusHook)(int32_t);
typedef struct corpusInfo { int32_t weight; corpusHook hook; corpusHook other; int64_t big; const char* name; int64_t flags; } corpusInfo;
typedef struct corpusRow { uint8_t tag; int64_t big; } corpusRow;
extern const corpusInfo corpusInfoTable;
extern const corpusRow corpusRows[3];

static inline int32_t corpusInfoCallC(int32_t x) { return corpusInfoTable.weight + corpusInfoTable.hook(x); }
static inline int32_t corpusInfoOtherC(int32_t x) { return corpusInfoTable.other(x); }
static inline int64_t corpusInfoBigC(void) { return corpusInfoTable.big; }
static inline int64_t corpusNameLenC(void) { int64_t n = 0; while (corpusInfoTable.name[n]) n++; return n; }
static inline int64_t corpusRowsSumC(void) { int64_t t = 0; for (int i = 0; i < 3; i++) t += corpusRows[i].tag + corpusRows[i].big; return t; }
static inline int64_t corpusFlagsC(void) { return corpusInfoTable.flags; }
