// The await group is std/core/promise/awaitGroup.cms on every target: the std module's C defines the
// group's C-ABI names and the kept runtime/promise/awaitGroup.c defines none of them.
// Runtime behaviour: corpus `awaitStructActorSpawn` and the spawn and await programs.

import { execFileResult, cwd, env } from "std/process";
import { writeFile, ensureDir, removeAll, readFile, readDir } from "std/fs";

const PORTED = ["msAwaitGroupInit", "msAwaitGroupFree", "msAwaitGroupCompleteSlot", "msAwaitGroupFailSlot",
	"msAwaitGroupCheckFailed", "msAwaitGroupBlocking", "msAwaitGroupBlockingWithDeadline", "msAwaitGroupExpire",
	"msAwaitGroupArmDeadline", "msAwaitGroupDisarmDeadline"];

function definesIn(text: string, name: string): boolean {
	for (const line of text.split("\n")) {
		if (line.contains(` ${name}(`) && line.endsWith(") {") && !line.startsWith(" ") && !line.startsWith("\t")) return true;
	}
	return false;
}

function moduleC(): string {
	const root = cwd();
	const mscEnv = env.get("MSC");
	const msc = mscEnv != "" ? mscEnv : `${root}/msc`;
	const at = `${root}/out/awaitGroupIsStd`;
	removeAll(at);
	ensureDir(at);
	writeFile(`${at}/prog.ms`, "function work(): int32 { return 1; }\nconst v = await spawn(() => work());\nconsole.log(`${v}`);\n");
	const r = execFileResult(msc, ["build", `${at}/prog.ms`, "--emit=c", "--output=prog"], at);
	if (r.exitCode != 0) return "error: " + r.errorOutput;
	for (const mode of readDir(`${at}/out`)) {
		for (const file of readDir(`${at}/out/${mode}`)) {
			if (file.endsWith("ZpromiseZawaitU47roupOcms.c")) {
				const text = readFile(`${at}/out/${mode}/${file}`);
				return text.ok ? text.value : "error: unreadable " + file;
			}
		}
	}
	return "error: no C unit ending ZpromiseZawaitU47roupOcms.c";
}

test "awaitGroupIsStd: the std module's C defines the group" {
	const c = moduleC();
	assert !c.startsWith("error:"), c;
	for (const name of PORTED) assert definesIn(c, name), `${name} is not defined by std/core/promise/awaitGroup.cms`;
}

test "awaitGroupIsStd: the kept await-group C defines none of it" {
	const kept = readFile(`${cwd()}/runtime/promise/awaitGroup.c`);
	assert kept.ok;
	const text = kept.ok ? kept.value : "";
	for (const name of PORTED) assert !text.contains(`${name}(`), `${name} is still in runtime/promise/awaitGroup.c`;
}
