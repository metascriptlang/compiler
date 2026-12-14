// The current-actor read the future path calls and the visit that runs an actor's jobs for a waiter are
// std/core/actor/jobs.cms, not runtime/actor/actor.c: the std module's C defines their C-ABI names and the kept C does
// not. The kept C keeps every global and thread-local the actor headers' inlines read. Runtime behaviour: the actor
// corpus programs.

import { execFileResult, cwd, env } from "std/process";
import { writeFile, ensureDir, removeAll, readFile, readDir } from "std/fs";

const FUNCTIONS = ["msActorCurrentNoHoist", "msActorVisitRunJobs", "msActorProcess", "msActorJobsEnsure", "msActorJobsTeardown", "msActorJobsFree"];
const KEPT = ["msActorEntered", "msActorSystemLive", "msNextActorRR", "msActorStealCount", "msActorsWithTimeout",
	"msActorsStopPending", "msActorsRetirePending", "msPidFreeHead", "msPidNextSlot", "msHazardHead", "msNextMonitorRef",
	"msSchedulerCount", "msNameRegistry", "msNameRegistryCap", "msNameRegistryCount", "msCycleDetectorActor", "msCurrentActor", "msMySchedulerID", "msSchedulers", "msActorSystemOnce", "msPidSegs", "msPidSegLock", "msMyHazard",
	"msNameRegistryLock", "msNameRegistryOnce"];

function definesIn(text: string, name: string): boolean {
	for (const line of text.split("\n")) {
		if (line.contains(` ${name}(`) && line.endsWith(") {") && !line.startsWith(" ") && !line.startsWith("\t")) return true;
	}
	return false;
}

function definesVariable(text: string, name: string): boolean {
	for (const line of text.split("\n")) {
		if (!line.startsWith(" ") && !line.startsWith("\t") && !line.startsWith("#") && !line.startsWith("/") && !line.startsWith("*")
				&& (line.contains(` ${name} =`) || line.contains(` ${name};`) || line.contains(` ${name}[`))) return true;
	}
	return false;
}

function moduleC(suffix: string): string {
	const root = cwd();
	const mscEnv = env.get("MSC");
	const msc = mscEnv != "" ? mscEnv : `${root}/msc`;
	const at = `${root}/out/actorAnchorIsStd/${suffix}`;
	removeAll(at);
	ensureDir(at);
	writeFile(`${at}/prog.ms`, "actor Echo { n: int32 = 0; echo(x: int32): int32 { return x + 1; } }\nasync function main(): Promise<void> { const e = new Echo(); console.log(await e.echo(1)); }\nawait main();\n");
	const r = execFileResult(msc, ["build", `${at}/prog.ms`, "--emit=c", "--output=prog"], at);
	if (r.exitCode != 0) return "error: " + r.errorOutput;
	for (const mode of readDir(`${at}/out`)) {
		for (const file of readDir(`${at}/out/${mode}`)) {
			if (file.endsWith(suffix)) {
				const text = readFile(`${at}/out/${mode}/${file}`);
				return text.ok ? text.value : "error: unreadable " + file;
			}
		}
	}
	return "error: no C unit ending " + suffix;
}

test "actorAnchorIsStd: the std module's C defines the two routines" {
	const jobs = moduleC("ZactorZjobsOcms.c");
	assert !jobs.startsWith("error:"), jobs;
	for (const name of FUNCTIONS) assert definesIn(jobs, name), `${name} is not defined by std/core/actor/jobs.cms`;
}

test "actorAnchorIsStd: the kept actor C defines neither and still defines every global and thread-local" {
	const kept = readFile(`${cwd()}/runtime/actor/actor.c`);
	assert kept.ok;
	const text = kept.ok ? kept.value : "";
	for (const name of FUNCTIONS) assert !definesIn(text, name), `${name} is still defined by runtime/actor/actor.c`;
	for (const name of KEPT) assert definesVariable(text, name), `${name} is gone from runtime/actor/actor.c`;
}

test "actorAnchorIsStd: the kept actor header declares the visit and the job queue and defines neither" {
	const kept = readFile(`${cwd()}/runtime/actor/actor.h`);
	assert kept.ok;
	const text = kept.ok ? kept.value : "";
	for (const name of FUNCTIONS) assert !definesIn(text, name), `${name} is still defined by runtime/actor/actor.h`;
}

function bodyOf(text: string, name: string): string {
	let body = "";
	let depth = -1;
	for (const line of text.split("\n")) {
		if (depth < 0) {
			if (definesIn(line, name)) depth = 1;
			continue;
		}
		for (const ch of line) {
			if (ch == "{".code) depth++;
			else if (ch == "}".code) depth--;
		}
		if (depth <= 0) return body;
		body = body + line + "\n";
	}
	return "";
}

test "actorAnchorIsStd: the visit pops the mailbox through its own inline copy, not the exported pop" {
	const jobs = moduleC("ZactorZjobsOcms.c");
	assert !jobs.startsWith("error:"), jobs;
	const body = bodyOf(jobs, "msActorProcess");
	assert body != "", `no msActorProcess body\n${jobs}`;
	assert body.contains("msMpscPop__SstdZcoreZactorZmailboxOcms"), `msActorProcess does not pop through the inline copy\n${body}`;
	assert !body.contains(" msMpscPop("), `msActorProcess calls the exported pop\n${body}`;
}
