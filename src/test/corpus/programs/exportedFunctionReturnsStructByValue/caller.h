#ifndef CORPUS_EXRET_CALLER_H
#define CORPUS_EXRET_CALLER_H
#include <stdint.h>
int64_t corpusExretPairFromC(int32_t kind);
int64_t corpusExretTinyFromC(int32_t kind);
int64_t corpusExretWideFromC(int64_t a);
struct corpusExretWide;
struct corpusExretWide corpusExretWideMadeByC(int64_t a);
#endif
