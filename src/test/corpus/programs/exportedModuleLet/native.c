#include "native.h"

extern int32_t corpusExportedTally;
extern int32_t corpusExportedDoubled;
extern _Thread_local int32_t corpusExportedMark;

void corpusTallyAdd(int32_t by) { corpusExportedTally += by; }
int32_t corpusTallyRead(void) { return corpusExportedTally; }
int32_t corpusDoubledRead(void) { return corpusExportedDoubled; }
void corpusMarkSet(int32_t n) { corpusExportedMark = n; }
int32_t corpusMarkRead(void) { return corpusExportedMark; }
