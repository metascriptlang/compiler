#include "runtime/hcr.h"
#include "runtime/hcrEngine.h"
#include "runtime/types.h"
#include "runtime/hcrTls.h"
#include <stddef.h>
#include <stdatomic.h>
#include <string.h>

#if defined(_WIN32) && defined(MS_HCR_CORE)
uint32_t msHcrTlsIndex;
#endif

static char* msHcrDir = NULL;
static char* msHcrStem = NULL;

static void msHcrFail(const char* moduleId, const char* reason) {
	fprintf(stderr, "HCR: module '%s': %s\n", moduleId != NULL ? moduleId : "<null>", reason);
	abort();
}

static void* msHcrAllocate(size_t size) {
	void* result = calloc(1, size);
	if (result == NULL) msHcrFail(NULL, "cannot allocate registry storage");
	return result;
}

static char* msHcrCopy(const char* text, const char* what) {
	if (text == NULL) msHcrFail(NULL, what);
	size_t length = strlen(text);
	char* copy = (char*)msHcrAllocate(length + 1);
	memcpy(copy, text, length + 1);
	return copy;
}

#if defined(__ANDROID__)
#include <fcntl.h>
#include <dlfcn.h>
#include <pthread.h>
#include <stdlib.h>
#include <unistd.h>

/* An app has no terminal: stdout and stderr go to logcat under the tag MetaScript (info and
 * error), so console output and an engine failure are visible from the PC. liblog is opened
 * here so that no program has to link it. */
typedef struct {
	int stream;
	int priority;
	int readEnd;
	pthread_t pump;
} msHcrLogStream;

static msHcrLogStream msHcrLogStreams[2] = { { 1, 4, -1 }, { 2, 6, -1 } };
static int (*msHcrLogWrite)(int priority, const char* tag, const char* text);

static void* msHcrLogPump(void* raw) {
	msHcrLogStream* stream = (msHcrLogStream*)raw;
	char text[1024];
	size_t used = 0;
	for (;;) {
		ssize_t got = read(stream->readEnd, text + used, sizeof(text) - 1 - used);
		if (got <= 0) break;
		used += (size_t)got;
		text[used] = 0;
		char* line = text;
		for (char* end; (end = strchr(line, '\n')) != NULL; line = end + 1) {
			*end = 0;
			msHcrLogWrite(stream->priority, "MetaScript", line);
		}
		used = strlen(line);
		if (used == sizeof(text) - 1) {
			msHcrLogWrite(stream->priority, "MetaScript", line);
			used = 0;
		}
		memmove(text, line, used);
	}
	if (used > 0) {
		text[used] = 0;
		msHcrLogWrite(stream->priority, "MetaScript", text);
	}
	return NULL;
}

/* exit() must not outrun the pumps: the last line is the reason the process ends. */
static void msHcrLogDrain(void) {
	fflush(NULL);
	for (int i = 0; i < 2; i++) {
		if (msHcrLogStreams[i].readEnd < 0) continue;
		close(msHcrLogStreams[i].stream);
		pthread_join(msHcrLogStreams[i].pump, NULL);
	}
}

static void msHcrLogToLogcat(void) {
	void* liblog = dlopen("liblog.so", RTLD_NOW);
	if (liblog == NULL) return;
	msHcrLogWrite = (int (*)(int, const char*, const char*))dlsym(liblog, "__android_log_write");
	if (msHcrLogWrite == NULL) return;
	for (int i = 0; i < 2; i++) {
		int ends[2];
		if (pipe2(ends, O_CLOEXEC) != 0) continue;
		dup2(ends[1], msHcrLogStreams[i].stream);
		close(ends[1]);
		if (pthread_create(&msHcrLogStreams[i].pump, NULL, msHcrLogPump, &msHcrLogStreams[i]) != 0) continue;
		msHcrLogStreams[i].readEnd = ends[0];
	}
	setvbuf(stdout, NULL, _IOLBF, 0);
	setvbuf(stderr, NULL, _IONBF, 0);
	atexit(msHcrLogDrain);
}
#endif

int32_t msHcrInvokeInit(void* raw) { return msHcrCallInitStatus(raw); }

void msHcrLaunch(const char* dir, const char* stem) {
	if (msHcrDir != NULL) {
		fprintf(stderr, "HCR: the engine was already launched from '%s'\n", msHcrDir);
		abort();
	}
#if defined(__ANDROID__)
	msHcrLogToLogcat();
#endif
	msHcrDir = msHcrCopy(dir, "launch directory");
	msHcrStem = msHcrCopy(stem, "launch stem");
	msHcrCoreInit();
}

msString msHcrLaunchDir(void) { return msStringFromCStr(msHcrDir != NULL ? msHcrDir : ""); }

msString msHcrLaunchStem(void) { return msStringFromCStr(msHcrStem != NULL ? msHcrStem : ""); }

/* Windows resumes a guard from its captured register context: the fatal trap restores it
 * directly, the vectored handler hands it back to the OS, so nothing jumps out of the dispatcher. */
#if defined(_WIN32)
int __cdecl _resetstkoflw(void);
#else
#include <setjmp.h>
#include <signal.h>
#include <pthread.h>
#endif

enum { MS_HCR_GUARD_OK = 0, MS_HCR_GUARD_FAULT = 1, MS_HCR_GUARD_FATAL = 2, MS_HCR_GUARD_THREW = 3 };

typedef struct MsHcrGuard {
#if defined(_WIN32)
	CONTEXT context;
#else
	sigjmp_buf env;
#endif
	volatile int kind;
	volatile unsigned long code;
	volatile uintptr_t address;
} MsHcrGuard;

static MsHcrGuard* volatile msHcrGuardActive = NULL;
static volatile unsigned long msHcrGuardOwner = 0;
static char msHcrGuardReason[512];
static int msHcrGuardInstalled = 0;

#if defined(_WIN32)
static unsigned long msHcrGuardThread(void) { return (unsigned long)GetCurrentThreadId(); }
#else
static unsigned long msHcrGuardThread(void) { return (unsigned long)pthread_self(); }
#endif

static MsHcrGuard* msHcrGuardHere(void) {
	MsHcrGuard* guard = msHcrGuardActive;
	return guard != NULL && msHcrGuardOwner == msHcrGuardThread() ? guard : NULL;
}

static void msHcrGuardFatal(void) {
	MsHcrGuard* guard = msHcrGuardHere();
	if (guard == NULL) return;
	guard->kind = MS_HCR_GUARD_FATAL;
#if defined(_WIN32)
	RtlRestoreContext(&guard->context, NULL);
#else
	siglongjmp(guard->env, 1);
#endif
}

#if defined(_WIN32)
static LONG CALLBACK msHcrGuardException(EXCEPTION_POINTERS* info) {
	DWORD code = info->ExceptionRecord->ExceptionCode;
	switch (code) {
	case EXCEPTION_ACCESS_VIOLATION:
	case EXCEPTION_ILLEGAL_INSTRUCTION:
	case EXCEPTION_PRIV_INSTRUCTION:
	case EXCEPTION_INT_DIVIDE_BY_ZERO:
	case EXCEPTION_INT_OVERFLOW:
	case EXCEPTION_DATATYPE_MISALIGNMENT:
	case EXCEPTION_ARRAY_BOUNDS_EXCEEDED:
	case EXCEPTION_STACK_OVERFLOW:
		break;
	default:
		return EXCEPTION_CONTINUE_SEARCH;
	}
	MsHcrGuard* guard = msHcrGuardHere();
	if (guard == NULL) return EXCEPTION_CONTINUE_SEARCH;
	guard->kind = MS_HCR_GUARD_FAULT;
	guard->code = code;
	guard->address = (uintptr_t)info->ExceptionRecord->ExceptionAddress;
	CONTEXT* to = info->ContextRecord;
	const CONTEXT* from = &guard->context;
	to->Rip = from->Rip;
	to->Rsp = from->Rsp;
	to->Rbp = from->Rbp;
	to->Rbx = from->Rbx;
	to->Rsi = from->Rsi;
	to->Rdi = from->Rdi;
	to->R12 = from->R12;
	to->R13 = from->R13;
	to->R14 = from->R14;
	to->R15 = from->R15;
	to->Rax = from->Rax;
	to->Rcx = from->Rcx;
	to->Rdx = from->Rdx;
	to->R8 = from->R8;
	to->R9 = from->R9;
	to->R10 = from->R10;
	to->R11 = from->R11;
	to->EFlags = from->EFlags;
	to->MxCsr = from->MxCsr;
	return EXCEPTION_CONTINUE_EXECUTION;
}

static void msHcrGuardInstall(void) {
	if (msHcrGuardInstalled) return;
	msHcrGuardInstalled = 1;
	ULONG reserve = 65536;
	SetThreadStackGuarantee(&reserve);
	AddVectoredExceptionHandler(1, msHcrGuardException);
	msFatalTrap = msHcrGuardFatal;
}

static const char* msHcrGuardFaultName(unsigned long code) {
	switch (code) {
	case EXCEPTION_ACCESS_VIOLATION: return "access violation";
	case EXCEPTION_ILLEGAL_INSTRUCTION: return "illegal instruction";
	case EXCEPTION_PRIV_INSTRUCTION: return "privileged instruction";
	case EXCEPTION_INT_DIVIDE_BY_ZERO: return "integer division by zero";
	case EXCEPTION_INT_OVERFLOW: return "integer overflow";
	case EXCEPTION_DATATYPE_MISALIGNMENT: return "misaligned access";
	case EXCEPTION_ARRAY_BOUNDS_EXCEEDED: return "array bounds exceeded";
	case EXCEPTION_STACK_OVERFLOW: return "stack overflow";
	default: return "fault";
	}
}
#else
static const int msHcrGuardSignals[] = { SIGSEGV, SIGBUS, SIGILL, SIGFPE, SIGABRT };
static struct sigaction msHcrGuardPrevious[sizeof(msHcrGuardSignals) / sizeof(msHcrGuardSignals[0])];
static _Thread_local void* msHcrGuardAltStack = NULL;

static void msHcrGuardSignal(int sig, siginfo_t* info, void* context) {
	(void)context;
	MsHcrGuard* guard = msHcrGuardHere();
	if (guard == NULL) {
		for (size_t i = 0; i < sizeof(msHcrGuardSignals) / sizeof(msHcrGuardSignals[0]); i++) {
			if (msHcrGuardSignals[i] == sig) sigaction(sig, &msHcrGuardPrevious[i], NULL);
		}
		if (sig == SIGABRT) raise(sig);
		return;
	}
	guard->kind = MS_HCR_GUARD_FAULT;
	guard->code = (unsigned long)sig;
	guard->address = (uintptr_t)info->si_addr;
	siglongjmp(guard->env, 1);
}

static void msHcrGuardInstall(void) {
	if (msHcrGuardAltStack == NULL) {
		size_t size = 65536;
		msHcrGuardAltStack = msHcrAllocate(size);
		stack_t stack;
		stack.ss_sp = msHcrGuardAltStack;
		stack.ss_size = size;
		stack.ss_flags = 0;
		sigaltstack(&stack, NULL);
	}
	if (msHcrGuardInstalled) return;
	msHcrGuardInstalled = 1;
	struct sigaction action;
	memset(&action, 0, sizeof(action));
	action.sa_sigaction = msHcrGuardSignal;
	action.sa_flags = SA_SIGINFO | SA_ONSTACK | SA_NODEFER;
	sigemptyset(&action.sa_mask);
	for (size_t i = 0; i < sizeof(msHcrGuardSignals) / sizeof(msHcrGuardSignals[0]); i++) {
		sigaction(msHcrGuardSignals[i], &action, &msHcrGuardPrevious[i]);
	}
	msFatalTrap = msHcrGuardFatal;
}

static const char* msHcrGuardFaultName(unsigned long code) {
	switch ((int)code) {
	case SIGSEGV: return "segmentation fault";
	case SIGBUS: return "bus error";
	case SIGILL: return "illegal instruction";
	case SIGFPE: return "arithmetic fault";
	case SIGABRT: return "abort";
	default: return "fault";
	}
}
#endif

typedef struct MsHcrGuardCall {
	void* fn;
	void* env;
	int32_t status;
	int kind;
	int keepThrow;
} MsHcrGuardCall;

static void msHcrGuardInvoke(MsHcrGuardCall* call) {
	if (call->kind == 0) ((void (*)(void*))call->fn)(call->env);
	else if (call->kind == 1) ((void (*)(void))call->fn)();
	else call->status = ((int32_t (*)(void))call->fn)();
}

struct msTaskFrame;
const struct msTaskFrame* msPoolFrameSwap(const struct msTaskFrame* frame);
int32_t msPoolRunningPeek(void);
int32_t msPoolSparesPeek(void);
void msPoolUnwound(int32_t running, int32_t spares, void* error);

static int32_t msHcrGuarded(MsHcrGuardCall* call) {
	/* A fault unwinds past the task frames and runs the call pushed: restore the thread's own. */
	const struct msTaskFrame* volatile frame = msPoolFrameSwap(NULL);
	volatile int32_t running = msPoolRunningPeek();
	volatile int32_t spares = msPoolSparesPeek();
	MsHcrGuard guard;
	guard.kind = MS_HCR_GUARD_OK;
	guard.code = 0;
	guard.address = 0;
	MsHcrGuard* volatile outer = msHcrGuardActive;
	volatile unsigned long outerOwner = msHcrGuardOwner;
	const msDropState drop = msSlabTLS.drop;
	msHcrGuardReason[0] = 0;
	msHcrGuardInstall();
#if defined(_WIN32)
	RtlCaptureContext(&guard.context);
	if (guard.kind == MS_HCR_GUARD_OK) {
#else
	if (sigsetjmp(guard.env, 1) == 0) {
#endif
		msHcrGuardOwner = msHcrGuardThread();
		msHcrGuardActive = &guard;
		msHcrGuardInvoke(call);
		msHcrGuardActive = outer;
		msHcrGuardOwner = outerOwner;
		msPoolFrameSwap(frame);
		if (!msErr) return MS_HCR_GUARD_OK;
		if (call->keepThrow) return MS_HCR_GUARD_THREW;
		guard.kind = MS_HCR_GUARD_THREW;
	}
	msHcrGuardActive = outer;
	msHcrGuardOwner = outerOwner;
	msPoolFrameSwap(frame);
	const int kind = guard.kind;
	const unsigned long code = guard.code;
	const uintptr_t address = guard.address;
#if defined(_WIN32)
	if (kind == MS_HCR_GUARD_FAULT && code == EXCEPTION_STACK_OVERFLOW) _resetstkoflw();
#endif
	if (kind == MS_HCR_GUARD_FAULT || kind == MS_HCR_GUARD_FATAL) msDropRestore(&drop);
	if (kind == MS_HCR_GUARD_FAULT) {
		snprintf(msHcrGuardReason, sizeof(msHcrGuardReason), "%s at %p", msHcrGuardFaultName(code), (void*)address);
	} else if (kind == MS_HCR_GUARD_FATAL) {
		snprintf(msHcrGuardReason, sizeof(msHcrGuardReason), "a fatal runtime error (reported above)");
	} else {
		msString message = msCurrException != NULL ? ((msError*)msCurrException)->message : MS_EMPTY_STRING;
		snprintf(msHcrGuardReason, sizeof(msHcrGuardReason), "an uncaught exception: %.*s",
		         (int)(msStrLen(message) < 400 ? msStrLen(message) : 400), msStrData(&message));
	}
	if (msCurrException != NULL) msDecrefAny((void*)msCurrException);
	msCurrException = NULL;
	msErr = false;
	msError* error = msPoolRunningPeek() > running ? msMakeError(msStringFromCStr(msHcrGuardReason)) : NULL;
	msPoolUnwound(running, spares, error);
	if (error != NULL) msDecrefAny(error);
	return kind;
}

int32_t msHcrGuardRun(msClosure body) {
	MsHcrGuardCall call = { (void*)body.fn, body.env, 0, 0 };
	return msHcrGuarded(&call);
}

int32_t msHcrGuardInit(void* raw) {
	MsHcrGuardCall call = { raw, NULL, 0, 1 };
	return msHcrGuarded(&call) != MS_HCR_GUARD_OK ? 1 : 0;
}

int32_t msHcrGuardProbe(void* raw) {
	MsHcrGuardCall call = { raw, NULL, 0, 2 };
	return msHcrGuarded(&call) != MS_HCR_GUARD_OK ? 1 : call.status;
}

msString msHcrGuardText(void) { return msStringFromCStr(msHcrGuardReason); }

static const char* msHcrDeferredName(msModuleRecord* record) {
	const char* id = msHcrDeferredId(record);
	return id != NULL ? id : record->name;
}

static void msHcrGuardModule(msModuleRecord* record, void (*fn)(void)) {
	const int initializing = fn == record->init;
	MsHcrGuardCall call = { (void*)fn, NULL, 0, 1, initializing };
	const int32_t kind = msHcrGuarded(&call);
	if (kind == MS_HCR_GUARD_OK || (kind == MS_HCR_GUARD_THREW && initializing)) return;
	fprintf(stderr, "HCR: module '%s' failed while %s with %s\n", msHcrDeferredName(record),
	        initializing ? "initializing on its first import" : "destroying its globals", msHcrGuardReason);
	exit(1);
}

void msHcrDefer(const char* moduleId, const char* name, void* init, void* deinit) {
	msHcrSetDeferred(moduleId, msModuleBind(name, (void (*)(void))init, (void (*)(void))deinit));
	msModuleGuard = msHcrGuardModule;
}

int32_t msHcrDeferredPending(const char* moduleId) {
	const msModuleRecord* record = (const msModuleRecord*)msHcrDeferredRecord(moduleId);
	return record != NULL && record->status == MS_MODULE_PENDING;
}
