#include <stdint.h>
typedef struct CorpusCfnSlot { void (*destroy)(void*); int32_t k; } CorpusCfnSlot;
int32_t corpusCfnCallSlot(void* slot);
int32_t corpusCfnRunThread(void* (*start)(void*), void* arg);
void* corpusCfnPlusTwenty(void);
int32_t corpusCfnApply(int32_t (*f)(int32_t), int32_t x);
