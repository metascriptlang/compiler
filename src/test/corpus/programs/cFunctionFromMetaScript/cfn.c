#include "cfn.h"
#include <stddef.h>
int32_t corpusCfnCallSlot(void* slot) {
	CorpusCfnSlot* s = (CorpusCfnSlot*)slot;
	if (s->destroy == NULL) return -s->k;
	s->destroy(&s->k);
	return s->k;
}
static int32_t corpusCfnAddTwenty(int32_t n) { return n + 20; }
void* corpusCfnPlusTwenty(void) { return (void*)corpusCfnAddTwenty; }
int32_t corpusCfnApply(int32_t (*f)(int32_t), int32_t x) { return f(x); }
#if defined(_WIN32)
#include <windows.h>
static void* (*corpusCfnEntry)(void*);
static void* corpusCfnResult;
static DWORD WINAPI corpusCfnBody(LPVOID arg) { corpusCfnResult = corpusCfnEntry(arg); return 0; }
int32_t corpusCfnRunThread(void* (*start)(void*), void* arg) {
	corpusCfnEntry = start;
	HANDLE t = CreateThread(NULL, 0, corpusCfnBody, arg, 0, NULL);
	if (t == NULL) return -1;
	WaitForSingleObject(t, INFINITE);
	CloseHandle(t);
	return corpusCfnResult == arg ? 1 : 0;
}
#else
#include <pthread.h>
int32_t corpusCfnRunThread(void* (*start)(void*), void* arg) {
	pthread_t t;
	void* result = NULL;
	if (pthread_create(&t, NULL, start, arg) != 0) return -1;
	pthread_join(t, &result);
	return result == arg ? 1 : 0;
}
#endif
