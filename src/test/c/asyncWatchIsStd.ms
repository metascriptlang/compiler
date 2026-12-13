// The async step's callback-ops table and the then, catch and finally tables are module consts of
// std/core/promise/asyncStep.cms and combinator.cms, passed by address, not statics of
// runtime/promise/dispatchMs.h and combinatorMs.h. Runtime behaviour: corpus `asyncAwaitJoins`,
// `actorAsyncReply`, `promiseHandlerThrowShapes`, `promiseErrorSharedByFinally`.

import { execFileResult, cwd, env } from "std/process";
import { writeFile, ensureDir, removeAll, readFile, readDir } from "std/fs";

const PROGRAM = "async function step(n: int32): Promise<int32> { await sleepAsync(1); return n + 1; }\nconst v = await step(1);\nconst w = await Promise.resolve(1).then((x) => x + 1).finally(() => {}).catch((e) => 0);\nconsole.log(`${v} ${w}`);\n";

function unitsC(suffixes: string[]): string[] {
	const root = cwd();
	const mscEnv = env.get("MSC");
	const msc = mscEnv != "" ? mscEnv : `${root}/msc`;
	const at = `${root}/out/asyncWatchIsStd`;
	removeAll(at);
	ensureDir(at);
	writeFile(`${at}/prog.ms`, PROGRAM);
	const r = execFileResult(msc, ["build", `${at}/prog.ms`, "--emit=c", "--output=prog"], at);
	if (r.exitCode != 0) return ["error: " + r.errorOutput];
	const found: string[] = [];
	for (const suffix of suffixes) {
		let text = "error: no C unit ending " + suffix;
		for (const mode of readDir(`${at}/out`)) {
			for (const file of readDir(`${at}/out/${mode}`)) {
				if (file.endsWith(suffix)) {
					const read = readFile(`${at}/out/${mode}/${file}`);
					text = read.ok ? read.value : "error: unreadable " + file;
				}
			}
		}
		found.push(text);
	}
	return found;
}

function staticDefinition(code: string, name: string): boolean {
	for (const line of code.split("\n")) {
		if (line.startsWith("msFutureCbOps " + name + "__") && line.includes(" = { .drop = ") && line.includes(".trace = ")) return true;
	}
	return false;
}

function storesTo(code: string, name: string): int32 {
	let stores = 0;
	for (const line of code.split("\n")) {
		if (line.startsWith("  " + name + "__") && line.includes(" = ")) stores += 1;
	}
	return stores;
}

test "asyncWatchIsStd: the step's table is a static definition in the std module, passed by address, with no init store" {
	const c = unitsC(["ZpromiseZasyncU53tepOcms.c"])[0];
	assert !c.startsWith("error:"), c;
	assert staticDefinition(c, "ASYNC_CB_OPS"), "ASYNC_CB_OPS is not a braced static definition";
	assert storesTo(c, "ASYNC_CB_OPS") == 0, "ASYNC_CB_OPS is assigned at module init";
	assert c.contains("(&(ASYNC_CB_OPS__"), "the table is not passed by address";
}

test "asyncWatchIsStd: the then, catch and finally tables are static definitions in the combinator module" {
	const c = unitsC(["ZpromiseZcombinatorOcms.c"])[0];
	assert !c.startsWith("error:"), c;
	for (const name of ["THEN_CB_OPS", "CATCH_CB_OPS", "FINALLY_CB_OPS"]) {
		assert staticDefinition(c, name), `${name} is not a braced static definition`;
		assert storesTo(c, name) == 0, `${name} is assigned at module init`;
	}
}

test "asyncWatchIsStd: the kept headers hold none of the watch routines or tables" {
	const dispatch = readFile(`${cwd()}/runtime/promise/dispatchMs.h`);
	const combinator = readFile(`${cwd()}/runtime/promise/combinatorMs.h`);
	assert dispatch.ok && combinator.ok;
	const d = dispatch.ok ? dispatch.value : "";
	const k = combinator.ok ? combinator.value : "";
	for (const name of ["msAsyncWatch", "msAsyncCbEnvDrop", "msAsyncCbEnvTrace"]) assert !d.contains(name), `${name} is still in runtime/promise/dispatchMs.h`;
	for (const name of ["CbOps", "msPromiseEnvWatch", "msPromiseEnvJobDrop", "msPromiseThenWatch", "msPromiseCatchWatch", "msPromiseFinallyWatch"]) assert !k.contains(name), `${name} is still in runtime/promise/combinatorMs.h`;
}
