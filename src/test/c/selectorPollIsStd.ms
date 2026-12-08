// The poll selector (WSAPoll, built for Windows only) is std/core/promise/selectorPoll.cms, not
// runtime/promise/selectorPoll.c: the std module's C defines the msSelector names and the C file is empty.
// Runtime behaviour: corpus `selectorRegisterPollUnregister`.

import { execFileResult, cwd, env } from "std/process";
import { writeFile, ensureDir, removeAll, readFile, readDir } from "std/fs";

const NAMES = ["msSelectorCreate", "msSelectorDestroy", "msSelectorRegister", "msSelectorUpdate", "msSelectorUnregister",
	"msSelectorGetFd", "msSelectorWake", "msSelectorPoll"];

function definesIn(text: string, name: string): boolean {
	for (const line of text.split("\n")) {
		if (line.contains(` ${name}(`) && line.endsWith(") {") && !line.startsWith(" ") && !line.startsWith("\t")) return true;
	}
	return false;
}

function windowsModuleC(): string {
	const root = cwd();
	const mscEnv = env.get("MSC");
	const msc = mscEnv != "" ? mscEnv : `${root}/msc`;
	const at = `${root}/out/selectorPollIsStd`;
	removeAll(at);
	ensureDir(at);
	writeFile(`${at}/prog.ms`, "import { createSelector } from \"std/runtime/selector\";\nconsole.log(`${createSelector()}`);\n");
	const r = execFileResult(msc, ["build", `${at}/prog.ms`, "--os=windows", "--emit=c", "--output=prog"], at);
	if (r.exitCode != 0) return "error: " + r.errorOutput;
	for (const mode of readDir(`${at}/out`)) {
		for (const file of readDir(`${at}/out/${mode}`)) {
			if (file.endsWith("ZselectorU50ollOcms.c")) {
				const text = readFile(`${at}/out/${mode}/${file}`);
				return text.ok ? text.value : "error: unreadable " + file;
			}
		}
	}
	return "error: no C unit ending ZselectorU50ollOcms.c";
}

test "selectorPollIsStd: the std module's C defines the poll selector for Windows" {
	const c = windowsModuleC();
	assert !c.startsWith("error:"), c;
	for (const name of NAMES) assert definesIn(c, name), `${name} is not defined by std/core/promise/selectorPoll.cms`;
	assert c.contains("WSAPoll("), "the module does not poll through WSAPoll";
}

test "selectorPollIsStd: runtime/promise/selectorPoll.c defines nothing and the build list does not name it" {
	const file = readFile(`${cwd()}/runtime/promise/selectorPoll.c`);
	assert !file.ok || (file.ok ? file.value : "").trim() == "", "runtime/promise/selectorPoll.c still has code";
	const compile = readFile(`${cwd()}/src/compiler/compile.ms`);
	assert compile.ok;
	assert !(compile.ok ? compile.value : "").contains("selectorPoll.c"), "src/compiler/compile.ms still builds selectorPoll.c";
}
