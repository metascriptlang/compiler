#include "thread.h"
#if defined(_WIN32)
#include <windows.h>
static DWORD WINAPI corpusBody(LPVOID arg) { return (DWORD)corpusExportedRaise((int32_t)(intptr_t)arg); }
int32_t corpusRunExportedOnThread(int32_t seed) {
	HANDLE t = CreateThread(NULL, 0, corpusBody, (LPVOID)(intptr_t)seed, 0, NULL);
	if (t == NULL) return -1;
	WaitForSingleObject(t, INFINITE);
	CloseHandle(t);
	return 1;
}
#else
#include <pthread.h>
static void* corpusBody(void* arg) { return (void*)(intptr_t)corpusExportedRaise((int32_t)(intptr_t)arg); }
int32_t corpusRunExportedOnThread(int32_t seed) {
	pthread_t t;
	if (pthread_create(&t, NULL, corpusBody, (void*)(intptr_t)seed) != 0) return -1;
	pthread_join(t, NULL);
	return 1;
}
#endif
