#include <stdint.h>

typedef struct CorpusPair { int32_t a; int32_t b; } CorpusPair;

static void* const corpusHandle = (void*)(intptr_t)-1;
static const char* const corpusName = "xconst";
static const CorpusPair corpusPair = { 3, 4 };
static const int32_t corpusLimit = 41;
