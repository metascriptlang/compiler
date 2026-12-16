#include "caller.h"

typedef struct corpusExretPair { int32_t kind; int64_t big; } corpusExretPair;
typedef struct corpusExretTiny { int32_t kind; } corpusExretTiny;
struct corpusExretWide { int64_t a; int64_t b; int64_t c; };
typedef struct corpusExretWide corpusExretWide;

corpusExretPair corpusExretMakePair(int32_t kind);
corpusExretTiny corpusExretMakeTiny(int32_t kind);
corpusExretWide corpusExretMakeWide(int64_t a);

int64_t corpusExretPairFromC(int32_t kind) { corpusExretPair p = corpusExretMakePair(kind); return p.kind * 100 + p.big; }
int64_t corpusExretTinyFromC(int32_t kind) { return corpusExretMakeTiny(kind).kind; }
int64_t corpusExretWideFromC(int64_t a) { corpusExretWide w = corpusExretMakeWide(a); return w.a * 100 + w.b * 10 + w.c; }
corpusExretWide corpusExretWideMadeByC(int64_t a) { corpusExretWide w = { a, a + 3, a + 4 }; return w; }
