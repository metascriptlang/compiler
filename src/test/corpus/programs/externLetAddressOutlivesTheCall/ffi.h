#include <stdint.h>

typedef struct CorpusInner { int32_t depth; } CorpusInner;
typedef struct CorpusRoots { void* head; CorpusInner inner; int32_t len; } CorpusRoots;

static CorpusRoots corpusRoots;
static CorpusRoots corpusSpare;
static inline CorpusRoots* corpusRootsAddress(void) { return &corpusRoots; }
static inline CorpusInner* corpusInnerAddress(void) { return &corpusRoots.inner; }
static inline void* corpusSwap(void** slot, void* value) { void* old = *slot; *slot = value; return old; }
