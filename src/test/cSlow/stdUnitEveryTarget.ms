import { execFileResult, cwd, env } from "std/process";
import { writeFile, ensureDir, removeAll } from "std/fs";
import { targetOsNamed } from "../../compiler/options";

const root = cwd();
const mscEnv = env.get("MSC");
const msc = mscEnv != "" ? mscEnv : `${root}/msc`;
const scratch = `${root}/out/stdUnitEveryTarget`;

function acceptedTargets(): string[] {
	const refused = targetOsNamed("?");
	if (refused.ok) throw new Error("internal: the unknown target '?' was accepted");
	const text = refused.error;
	const list = text.slice(text.indexOf("Valid targets: ") + "Valid targets: ".length);
	return list.split(", ").map((name: string): string => name.trim());
}

function stdUnitLine(os: string, cache: string, dir: string, mode: string = ""): string {
	env.set("MSC_GLOBAL_CACHE_DIR", cache);
	const args = ["check", "p.ms", "-t", `--os=${os}`, "--colors=off"];
	if (mode != "") args.push(mode);
	const r = execFileResult(msc, args, dir);
	env.set("MSC_GLOBAL_CACHE_DIR", "");
	for (const line of (r.output + r.errorOutput).split("\n")) {
		if (line.trim().startsWith("stdUnit:")) return line.trim();
	}
	return `no stdUnit line: ${r.output}${r.errorOutput}`;
}

test "every accepted target os writes the std unit on its first check and hits it on its second" {
	const targets = acceptedTargets();
	assert targets.length >= 9, targets.join(",");
	removeAll(scratch);
	let failures = "";
	for (const os of targets) {
		const dir = `${scratch}/${os}`;
		ensureDir(dir);
		writeFile(`${dir}/p.ms`, "console.log(1);\n");
		const first = stdUnitLine(os, `${dir}/cache`, dir);
		const second = stdUnitLine(os, `${dir}/cache`, dir);
		if (!first.startsWith("stdUnit: state=written") || !second.startsWith("stdUnit: state=hit")) failures = `${failures}${os}: ${first} | ${second}\n`;
	}
	removeAll(scratch);
	assert failures == "", failures;
}

test "every build mode writes the std unit, so no std diagnostic of one mode turns module segments off" {
	removeAll(scratch);
	let failures = "";
	for (const mode of ["", "--release", "--danger"]) {
		const dir = `${scratch}/mode${mode}`;
		ensureDir(dir);
		writeFile(`${dir}/p.ms`, "console.log(1);\n");
		const first = stdUnitLine("linux", `${dir}/cache`, dir, mode);
		if (!first.startsWith("stdUnit: state=written")) failures = `${failures}${mode == "" ? "debug" : mode}: ${first}\n`;
	}
	removeAll(scratch);
	assert failures == "", failures;
}
