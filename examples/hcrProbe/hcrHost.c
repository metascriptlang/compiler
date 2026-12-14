#include <dlfcn.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include <unistd.h>

#if defined(__APPLE__)
#define HCR_PROBE_EXT ".dylib"
#else
#define HCR_PROBE_EXT ".so"
#endif

typedef struct {
	void* current;
	void* entry;
} HcrProbeCell;

typedef const char* (*HcrProbeTextFn)(void);
typedef const char* const* (*HcrProbeListFn)(void);

typedef struct {
	void* handle;
	void (*coreInit)(void);
	void (*stageBegin)(void);
	void (*stageEnd)(void);
	int32_t (*staged)(const char*);
	void (*commit)(const char*);
	void (*rollback)(const char*);
	void (*discard)(const char*);
	void (*finalize)(const char*);
	HcrProbeCell* (*bind)(const char*, const char*, const char*);
	int32_t (*callInitStatus)(void*);
} HcrProbeCore;

static HcrProbeCore hcrProbeCore;

static inline int32_t hcrProbeOpenCore(const char* imagePath) {
	if (hcrProbeCore.handle != NULL) return 1;
	const char* slash = strrchr(imagePath, '/');
	const char* backslash = strrchr(imagePath, '\\');
	if (backslash != NULL && (slash == NULL || backslash > slash)) slash = backslash;
	const char* dot = strrchr(imagePath, '.');
	if (dot == NULL || (slash != NULL && dot < slash)) dot = imagePath + strlen(imagePath);
	size_t prefix = (size_t)(dot - imagePath);
	char path[4096];
	if (prefix + sizeof(".core" HCR_PROBE_EXT) > sizeof(path)) return 0;
	memcpy(path, imagePath, prefix);
	memcpy(path + prefix, ".core" HCR_PROBE_EXT, sizeof(".core" HCR_PROBE_EXT));
	void* handle = dlopen(path, RTLD_NOW | RTLD_LOCAL);
	if (handle == NULL) return 0;
	HcrProbeCore core = {0};
	core.handle = handle;
	core.coreInit = (void (*)(void))dlsym(handle, "msHcrCoreInit");
	core.stageBegin = (void (*)(void))dlsym(handle, "msHcrStageBegin");
	core.stageEnd = (void (*)(void))dlsym(handle, "msHcrStageEnd");
	core.staged = (int32_t (*)(const char*))dlsym(handle, "msHcrStaged");
	core.commit = (void (*)(const char*))dlsym(handle, "msHcrCommit");
	core.rollback = (void (*)(const char*))dlsym(handle, "msHcrRollback");
	core.discard = (void (*)(const char*))dlsym(handle, "msHcrDiscard");
	core.finalize = (void (*)(const char*))dlsym(handle, "msHcrFinalize");
	core.bind = (HcrProbeCell* (*)(const char*, const char*, const char*))dlsym(handle, "msHcrBind");
	core.callInitStatus = (int32_t (*)(void*))dlsym(handle, "msHcrGuardInit");
	if (core.coreInit == NULL || core.stageBegin == NULL || core.stageEnd == NULL ||
		core.staged == NULL || core.commit == NULL || core.rollback == NULL ||
		core.discard == NULL || core.finalize == NULL || core.bind == NULL ||
		core.callInitStatus == NULL) {
		dlclose(handle);
		return 0;
	}
	hcrProbeCore = core;
	hcrProbeCore.coreInit();
	return 1;
}

static inline const char* hcrProbeModuleId(void* handle) {
	return ((HcrProbeTextFn)dlsym(handle, "HcrModuleId000"))();
}

static inline const char* const* hcrProbeMetadata(void* handle, const char* name) {
	return ((HcrProbeListFn)dlsym(handle, name))();
}

static inline int32_t hcrProbeValidate(void* handle, const char* probe) {
	const char* required[] = {
		"DatInit000", "Init000", "HcrModuleId000", "HcrFunctions000",
		"HcrVariables000", "HcrBindings000", "HcrImports000", "HcrTypeKeys000"
	};
	for (size_t i = 0; i < sizeof(required) / sizeof(required[0]); ++i) {
		if (dlsym(handle, required[i]) == NULL) return 0;
	}
	if (probe != NULL && probe[0] != '\0' && dlsym(handle, probe) == NULL) return 0;
	const char* id = hcrProbeModuleId(handle);
	if (id == NULL || id[0] == '\0') return 0;
	const char* const* variables = hcrProbeMetadata(handle, "HcrVariables000");
	if (variables == NULL || variables[0] == NULL || variables[1] == NULL) return 0;
	return 1;
}

static inline int32_t hcrProbeSameModule(void* current, void* candidate) {
	return strcmp(hcrProbeModuleId(current), hcrProbeModuleId(candidate)) == 0;
}

static inline int32_t hcrProbeSameTypes(void* current, void* candidate) {
	const char* const* old = hcrProbeMetadata(current, "HcrTypeKeys000");
	const char* const* next = hcrProbeMetadata(candidate, "HcrTypeKeys000");
	for (size_t i = 0; old[i] != NULL; i += 2) {
		int found = 0;
		for (size_t j = 0; next[j] != NULL; j += 2) {
			if (strcmp(old[i], next[j]) != 0) continue;
			if (strcmp(old[i + 1], next[j + 1]) != 0) return 0;
			found = 1;
			break;
		}
		if (!found) return 0;
	}
	return 1;
}

static inline int32_t hcrProbeCallDatInit(void* handle) {
	return hcrProbeCore.callInitStatus(dlsym(handle, "DatInit000"));
}

static inline int32_t hcrProbeCallInit(void* handle) {
	return hcrProbeCore.callInitStatus(dlsym(handle, "Init000"));
}

static inline void* hcrProbeState(void* handle) {
	const char* const* variables = hcrProbeMetadata(handle, "HcrVariables000");
	return hcrProbeCore.bind(hcrProbeModuleId(handle), variables[0], variables[1])->current;
}

static inline void hcrProbeStageBegin(void) { hcrProbeCore.stageBegin(); }
static inline void hcrProbeStageEnd(void) { hcrProbeCore.stageEnd(); }
static inline int32_t hcrProbeStaged(void* handle) { return hcrProbeCore.staged(hcrProbeModuleId(handle)); }
static inline void hcrProbeCommit(void* handle) { hcrProbeCore.commit(hcrProbeModuleId(handle)); }
static inline void hcrProbeRollback(void* handle) { hcrProbeCore.rollback(hcrProbeModuleId(handle)); }
static inline void hcrProbeDiscard(void* handle) { hcrProbeCore.discard(hcrProbeModuleId(handle)); }
static inline void hcrProbeFinalize(void* handle) { hcrProbeCore.finalize(hcrProbeModuleId(handle)); }

typedef int32_t (*ProbeFn)(void);

typedef struct {
	void* handle;
	void* state;
	const char* path;
} HcrModule;

static int hcrLoadInitial(HcrModule* module, const char* path, const char* probe) {
	if (!hcrProbeOpenCore(path)) {
		fprintf(stderr, "HCR: core load or symbol resolution failed for %s\n", path);
		return 0;
	}
	void* handle = dlopen(path, RTLD_NOW | RTLD_LOCAL);
	if (handle == NULL) {
		fprintf(stderr, "dlopen: %s\n", dlerror());
		return 0;
	}
	if (!hcrProbeValidate(handle, probe)) {
		fprintf(stderr, "HCR: required image symbol or variable metadata missing in %s\n", path);
		dlclose(handle);
		return 0;
	}
	if (hcrProbeCallDatInit(handle) || hcrProbeCallInit(handle)) {
		fprintf(stderr, "HCR: initial initialization failed for %s\n", path);
		return 0;
	}
	*module = (HcrModule){handle, hcrProbeState(handle), path};
	return 1;
}

static int hcrReject(void* handle, const char* path, const char* reason) {
	if (handle != NULL) dlclose(handle);
	printf("HCR-PROBE rejected %s (%s)\n", path, reason);
	return 0;
}

static int hcrTryReload(HcrModule* current, const char* imagePath, const char* path, const char* probe) {
	void* handle = dlopen(imagePath, RTLD_NOW | RTLD_LOCAL);
	if (handle == NULL) {
		fprintf(stderr, "dlopen: %s\n", dlerror());
		return hcrReject(NULL, path, "dlopen");
	}
	if (!hcrProbeValidate(handle, probe)) return hcrReject(handle, path, "dlsym");
	if (!hcrProbeSameModule(current->handle, handle)) return hcrReject(handle, path, "identity");
	if (!hcrProbeSameTypes(current->handle, handle)) {
		fprintf(stderr, "HCR: restart required for changed type layout in %s\n", path);
		return hcrReject(handle, path, "layout");
	}
	hcrProbeStageBegin();
	int32_t failed = hcrProbeCallDatInit(handle);
	hcrProbeStageEnd();
	if (failed || !hcrProbeStaged(handle)) {
		hcrProbeDiscard(handle);
		return hcrReject(handle, path, "init");
	}
	hcrProbeCommit(handle);
	if (hcrProbeCallInit(handle)) {
		hcrProbeRollback(handle);
		return hcrReject(NULL, path, "init");
	}
	hcrProbeFinalize(handle);
	*current = (HcrModule){handle, hcrProbeState(handle), path};
	printf("HCR-PROBE reloaded %s state=%p\n", path, current->state);
	return 1;
}

static int hcrPrintCall(const HcrModule* module, const char* symbol) {
	ProbeFn fn = (ProbeFn)dlsym(module->handle, symbol);
	if (fn == NULL) {
		fprintf(stderr, "HCR: missing probe %s in %s\n", symbol, module->path);
		return 0;
	}
	printf("HCR-PROBE call %s -> %d\n", module->path, fn());
	return 1;
}

static int runProbe(int argc, char** argv) {
	if ((argc - 2) % 2 != 0) return 1;
	HcrModule module = {0};
	if (!hcrLoadInitial(&module, argv[3], argv[2])) return 1;
	printf("HCR-PROBE loaded %s state=%p\n", module.path, module.state);
	const char* currentSymbol = argv[2];
	if (!hcrPrintCall(&module, currentSymbol)) return 1;
	for (int i = 4; i + 1 < argc; i += 2) {
		if (hcrTryReload(&module, argv[i + 1], argv[i + 1], argv[i])) currentSymbol = argv[i];
		if (!hcrPrintCall(&module, currentSymbol)) return 1;
	}
	return 0;
}

static int hcrCopyCandidate(const char* path, char* copy, size_t capacity, unsigned generation) {
	int length = snprintf(copy, capacity, "%s.reload.%ld.%u%s", path, (long)getpid(), generation, HCR_PROBE_EXT);
	if (length < 0 || (size_t)length >= capacity) return 0;
	FILE* input = fopen(path, "rb");
	if (input == NULL) return 0;
	FILE* output = fopen(copy, "wb");
	if (output == NULL) { fclose(input); return 0; }
	char buffer[65536];
	size_t size;
	int ok = 1;
	while ((size = fread(buffer, 1, sizeof(buffer), input)) != 0) {
		if (fwrite(buffer, 1, size, output) != size) { ok = 0; break; }
	}
	if (ferror(input)) ok = 0;
	fclose(input);
	if (fclose(output) != 0) ok = 0;
	if (!ok) unlink(copy);
	return ok;
}

int main(int argc, char** argv) {
	if (argc >= 4 && strcmp(argv[1], "--probe") == 0) return runProbe(argc, argv);
	if (argc != 2) {
		fprintf(stderr, "Usage: hcrHost <module.so>\n"
			"       hcrHost --probe <sym1> <gen1.so> [<sym2> <gen2.so> ...]\n");
		return 1;
	}
	HcrModule module = {0};
	if (!hcrLoadInitial(&module, argv[1], NULL)) return 1;
	printf("Module loaded. State: %p\n", module.state);
	printf("Press Enter to reload, 'q' to quit.\n");
	char line[256];
	unsigned generation = 0;
	while (fgets(line, sizeof(line), stdin)) {
		if (line[0] == 'q') break;
		char copy[4096];
		if (!hcrCopyCandidate(argv[1], copy, sizeof(copy), ++generation)) {
			fprintf(stderr, "HCR: cannot copy candidate %s; current retained\n", argv[1]);
			continue;
		}
		hcrTryReload(&module, copy, argv[1], NULL);
		unlink(copy);
	}
	return 0;
}
