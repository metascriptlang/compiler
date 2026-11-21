// The load-only entry: check a saved Raiser program and run its module bodies, linking no parser, checker or transform.

import { RaiserContext, createContext, load, execute } from "../raiser/context";
import { LoadError, LoadErrorKind, loadRaiserArtifact } from "../raiser/artifact";
import { RAISER_RUNTIME_FINGERPRINT } from "../raiser/fingerprint";
import { registerRuntimeHosts, closeHostChildren } from "../raiser/hostTable";

export { LoadError, LoadErrorKind } from "../raiser/artifact";

export interface LoadedRun {
	run: RaiserContext;
	output: string[];
}

// A danger build drops the run-time checks a loaded program leans on (closure signatures, slot masks), so it loads none.
export function loadsPrograms(): boolean {
	when (mode == "danger") { return false; }
	return true;
}

export function runSavedProgram(bytes: uint8[], argv: string[]): Result<LoadedRun, LoadError> {
	if (!loadsPrograms()) return Result.err({ kind: LoadErrorKind.DangerBuild, message: "this runtime is a --danger build, which loads no saved program" });
	registerRuntimeHosts();
	const loaded = loadRaiserArtifact(bytes, RAISER_RUNTIME_FINGERPRINT);
	if (!loaded.ok) return Result.err(loaded.error);
	const output: string[] = [];
	const ctx = createContext(false);
	ctx.programArgv = argv;
	ctx.hostTurns = true;
	ctx.printSink = (text: string): void => { output.push(text); };
	load(ctx, loaded.value);
	execute(ctx);
	closeHostChildren();
	return Result.ok({ run: ctx, output });
}
