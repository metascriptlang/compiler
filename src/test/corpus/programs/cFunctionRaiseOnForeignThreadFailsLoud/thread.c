#include "thread.h"
#if defined(_WIN32)
#include <windows.h>
static void* (*corpusEntry)(void*);
static DWORD WINAPI corpusBody(LPVOID arg) { corpusEntry(arg); return 0; }
int32_t corpusRunOnThread(void* (*start)(void*), void* arg) {
	corpusEntry = start;
	HANDLE t = CreateThread(NULL, 0, corpusBody, arg, 0, NULL);
	if (t == NULL) return -1;
	WaitForSingleObject(t, INFINITE);
	CloseHandle(t);
	return 1;
}
#else
#include <pthread.h>
int32_t corpusRunOnThread(void* (*start)(void*), void* arg) {
	pthread_t t;
	if (pthread_create(&t, NULL, start, arg) != 0) return -1;
	pthread_join(t, NULL);
	return 1;
}
#endif
