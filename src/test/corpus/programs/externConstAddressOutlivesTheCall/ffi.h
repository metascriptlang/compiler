#include <stdint.h>

typedef struct CorpusInner { int32_t depth; } CorpusInner;
typedef struct CorpusRoots { void* head; CorpusInner inner; int32_t len; } CorpusRoots;

static const CorpusRoots corpusRoots = { 0, { 5 }, 7 };
static const CorpusRoots corpusSpare = { 0, { 9 }, 8 };
static inline const CorpusRoots* corpusRootsAddress(void) { return &corpusRoots; }
static inline const CorpusInner* corpusInnerAddress(void) { return &corpusRoots.inner; }
