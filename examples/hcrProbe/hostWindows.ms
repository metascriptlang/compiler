import { argv, exit } from "std/process";
import { writeStderr } from "std/io";
import { imageOpen, imageSymbol, imageClose, imageFailure, imageExt } from "std/hcr/image";

type TextFn = CFunction<() => cstring>;
type ListFn = CFunction<() => Ptr<cstring>>;
type VoidFn = CFunction<() => void>;
type IntFn = CFunction<() => int32>;
type NameFn = CFunction<(moduleId: cstring) => void>;
type NameIntFn = CFunction<(moduleId: cstring) => int32>;
type InitFn = CFunction<(raw: Ptr<void>) => int32>;
type BindFn = CFunction<(moduleId: cstring, symbol: cstring, key: cstring) => Ptr<Ptr<void>>>;

extern function msStringFromCStr(s: cstring): string;

enum HcrFailureKind {
	Load,
	Symbol,
	Identity,
	Layout,
	Init,
}

struct HcrFailure {
	kind: HcrFailureKind;
	reason: string;
}

struct HcrImage {
	handle: Ptr<void>;
	probe: Ptr<void>;
}

struct HcrModule {
	image: HcrImage;
	state: Ptr<void>;
	path: string;
}

struct HcrCore {
	handle: Ptr<void>;
	stageBegin: VoidFn;
	stageEnd: VoidFn;
	staged: NameIntFn;
	commit: NameFn;
	rollback: NameFn;
	discard: NameFn;
	finalize: NameFn;
	bind: BindFn;
	callInit: InitFn;
}

let core: HcrCore | null = null;

function text(handle: Ptr<void>, name: string): string {
	return msStringFromCStr((imageSymbol(handle, name) as TextFn)() as cstring);
}

function list(handle: Ptr<void>, name: string): Ptr<cstring> {
	return (imageSymbol(handle, name) as ListFn)();
}

function openCore(imagePath: string): boolean {
	if (core != null) return true;
	const slash = Math.max(imagePath.lastIndexOf("/"), imagePath.lastIndexOf("\\"));
	const dot = imagePath.lastIndexOf(".");
	const prefix = dot > slash ? imagePath.substring(0, dot) : imagePath;
	const handle = imageOpen(`${prefix}.core${imageExt()}`);
	if (handle == null) return false;
	const names = ["msHcrCoreInit", "msHcrStageBegin", "msHcrStageEnd", "msHcrStaged", "msHcrCommit",
		"msHcrRollback", "msHcrDiscard", "msHcrFinalize", "msHcrBind", "msHcrGuardInit"];
	for (const name of names) {
		if (imageSymbol(handle, name) == null) {
			imageClose(handle);
			return false;
		}
	}
	core = {
		handle: handle,
		stageBegin: imageSymbol(handle, "msHcrStageBegin") as VoidFn,
		stageEnd: imageSymbol(handle, "msHcrStageEnd") as VoidFn,
		staged: imageSymbol(handle, "msHcrStaged") as NameIntFn,
		commit: imageSymbol(handle, "msHcrCommit") as NameFn,
		rollback: imageSymbol(handle, "msHcrRollback") as NameFn,
		discard: imageSymbol(handle, "msHcrDiscard") as NameFn,
		finalize: imageSymbol(handle, "msHcrFinalize") as NameFn,
		bind: imageSymbol(handle, "msHcrBind") as BindFn,
		callInit: imageSymbol(handle, "msHcrGuardInit") as InitFn,
	};
	(imageSymbol(handle, "msHcrCoreInit") as VoidFn)();
	return true;
}

function moduleId(handle: Ptr<void>): string {
	return text(handle, "HcrModuleId000");
}

function validateImage(handle: Ptr<void>, probe: string): boolean {
	const required = ["DatInit000", "Init000", "HcrModuleId000", "HcrFunctions000",
		"HcrVariables000", "HcrBindings000", "HcrImports000", "HcrTypeKeys000"];
	for (const name of required) {
		if (imageSymbol(handle, name) == null) return false;
	}
	if (imageSymbol(handle, probe) == null) return false;
	if (moduleId(handle) == "") return false;
	const variables = list(handle, "HcrVariables000");
	return variables[0] != null && variables[1] != null;
}

function sameTypes(current: Ptr<void>, candidate: Ptr<void>): boolean {
	const old = list(current, "HcrTypeKeys000");
	const next = list(candidate, "HcrTypeKeys000");
	for (let i: int32 = 0; old[i] != null; i += 2) {
		let found = false;
		for (let j: int32 = 0; next[j] != null; j += 2) {
			if (msStringFromCStr(old[i]) != msStringFromCStr(next[j])) continue;
			if (msStringFromCStr(old[i + 1]) != msStringFromCStr(next[j + 1])) return false;
			found = true;
			break;
		}
		if (!found) return false;
	}
	return true;
}

function callInit(handle: Ptr<void>, name: string): int32 {
	return (core!.callInit)(imageSymbol(handle, name));
}

function variableState(handle: Ptr<void>): Ptr<void> {
	const variables = list(handle, "HcrVariables000");
	const cell = (core!.bind)(moduleId(handle) as cstring, variables[0], variables[1]);
	return cell[0];
}

function resolveImage(path: string): Result<HcrImage, HcrFailure> {
	const handle = imageOpen(path);
	if (handle == null) {
		return Result.err({ kind: HcrFailureKind.Load, reason: imageFailure() });
	}
	if (!validateImage(handle, "hcrProbeBump")) {
		imageClose(handle);
		return Result.err({ kind: HcrFailureKind.Symbol, reason: "" });
	}
	return Result.ok({ handle: handle, probe: imageSymbol(handle, "hcrProbeBump") });
}

function loadInitial(path: string): Result<HcrModule, HcrFailure> {
	if (!openCore(path)) {
		return Result.err({ kind: HcrFailureKind.Load, reason: imageFailure() });
	}
	const resolved = resolveImage(path);
	if (!resolved.ok) return Result.err(resolved.error);
	const image = resolved.value;
	if (callInit(image.handle, "DatInit000") != 0 || callInit(image.handle, "Init000") != 0) {
		return Result.err({ kind: HcrFailureKind.Init, reason: "" });
	}
	return Result.ok({ image: image, state: variableState(image.handle), path: path });
}

function loadCandidate(path: string, current: HcrModule): Result<HcrModule, HcrFailure> {
	const resolved = resolveImage(path);
	if (!resolved.ok) return Result.err(resolved.error);
	const image = resolved.value;
	const id = moduleId(image.handle) as cstring;
	if (moduleId(current.image.handle) != moduleId(image.handle)) {
		imageClose(image.handle);
		return Result.err({ kind: HcrFailureKind.Identity, reason: "" });
	}
	if (!sameTypes(current.image.handle, image.handle)) {
		imageClose(image.handle);
		return Result.err({ kind: HcrFailureKind.Layout, reason: "" });
	}
	(core!.stageBegin)();
	const failed = callInit(image.handle, "DatInit000");
	(core!.stageEnd)();
	if (failed != 0 || (core!.staged)(id) == 0) {
		(core!.discard)(id);
		imageClose(image.handle);
		return Result.err({ kind: HcrFailureKind.Init, reason: "" });
	}
	(core!.commit)(id);
	if (callInit(image.handle, "Init000") != 0) {
		(core!.rollback)(id);
		return Result.err({ kind: HcrFailureKind.Init, reason: "" });
	}
	(core!.finalize)(id);
	return Result.ok({ image: image, state: variableState(image.handle), path: path });
}

function failureLabel(kind: HcrFailureKind): string {
	return match (kind) {
		HcrFailureKind.Load => "load",
		HcrFailureKind.Symbol => "symbol",
		HcrFailureKind.Identity => "identity",
		HcrFailureKind.Layout => "layout",
		HcrFailureKind.Init => "init",
	};
}

function reportFailure(path: string, failure: HcrFailure): void {
	const label = failureLabel(failure.kind);
	writeStderr("HCR: " + label + " failed for " + path + ": " + failure.reason + "\n");
}

function printCall(module: HcrModule): void {
	const value = (module.image.probe as IntFn)();
	console.log("HCR-PROBE call " + module.path + " -> " + value.toString());
}

if (argv.length < 2) {
	writeStderr("Usage: hcrHostWindows <generation.dll> [generation.dll ...]\n");
	exit(2);
}

const initial = loadInitial(argv[1]);
if (!initial.ok) {
	reportFailure(argv[1], initial.error);
	exit(1);
}
let current = initial.value;
console.log("HCR-PROBE loaded " + current.path + " state=" + (current.state as uint64).toString());
printCall(current);

for (let i = 2; i < argv.length; i += 1) {
	const path = argv[i];
	const candidate = loadCandidate(path, current);
	if (candidate.ok) {
		current = candidate.value;
		const stateAddress = (current.state as uint64).toString();
		console.log("HCR-PROBE reloaded " + current.path + " state=" + stateAddress);
	} else {
		reportFailure(path, candidate.error);
		console.log("HCR-PROBE rejected " + path + " (" + failureLabel(candidate.error.kind) + ")");
	}
	printCall(current);
}
