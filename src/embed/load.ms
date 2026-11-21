// The load-only entry: check a saved Raiser program and run its module bodies, linking no parser, checker or transform.

import { RaiserContext, createContext, load, execute } from "../raiser/context";
import { LoadError, LoadErrorKind, LoadedArtifact, readArtifactOver, reloadRaiserArtifact } from "../raiser/artifact";
import { linkChunks } from "../raiser/chunk";
import { RaiserModule } from "../raiser/module";
import { RAISER_RUNTIME_FINGERPRINT } from "../raiser/fingerprint";
import { registerRuntimeHosts, closeHostChildren } from "../raiser/hostTable";

export { LoadError, LoadErrorKind, LoadedArtifact } from "../raiser/artifact";

export interface LoadedRun {
	run: RaiserContext;
	output: string[];
	artifact: LoadedArtifact;
}

// A danger build drops the run-time checks a loaded program leans on (closure signatures, slot masks), so it loads none.
export function loadsPrograms(): boolean {
	when (mode == "danger") { return false; }
	return true;
}

function runRead(read: Result<LoadedArtifact, LoadError>, argv: string[]): Result<LoadedRun, LoadError> {
	if (!read.ok) return Result.err(read.error);
	let mod: RaiserModule | null = null;
	try {
		mod = linkChunks(read.value.set).module;
	} catch (e) {
		return Result.err({ kind: LoadErrorKind.Malformed, message: `the chunks do not link: ${e.message}` });
	}
	const output: string[] = [];
	const ctx = createContext(false);
	ctx.programArgv = argv;
	ctx.hostTurns = true;
	ctx.printSink = (text: string): void => { output.push(text); };
	load(ctx, mod!);
	execute(ctx);
	closeHostChildren();
	return Result.ok({ run: ctx, output, artifact: read.value });
}

function refusedHere(): LoadError | null {
	if (!loadsPrograms()) return { kind: LoadErrorKind.DangerBuild, message: "this runtime is a --danger build, which loads no saved program" };
	registerRuntimeHosts();
	return null;
}

export function runSavedProgram(bytes: uint8[], argv: string[]): Result<LoadedRun, LoadError> {
	const refused = refusedHere();
	if (refused != null) return Result.err(refused!);
	return runRead(readArtifactOver(bytes, RAISER_RUNTIME_FINGERPRINT, null), argv);
}

// A changed program for `running` in a fresh VM: only the chunks it changed are read and checked, and its module bodies run anew.
export function rerunSavedProgram(bytes: uint8[], argv: string[], running: LoadedArtifact): Result<LoadedRun, LoadError> {
	const refused = refusedHere();
	if (refused != null) return Result.err(refused!);
	return runRead(reloadRaiserArtifact(bytes, RAISER_RUNTIME_FINGERPRINT, running), argv);
}
