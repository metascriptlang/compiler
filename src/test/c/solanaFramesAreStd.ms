// The CPI and seed-walk frames of a Solana program are std/solana/kernel.cms and simulatorSeeds.ms, not
// runtime/solana/solana.h: the program's C defines them and calls them by their std names, and the header
// holds none of them.

import { execFileResult, cwd, env } from "std/process";
import { writeFile, ensureDir, removeAll, readFile, readDir } from "std/fs";

function programC(mode: string): string {
	const root = cwd();
	const mscEnv = env.get("MSC");
	const msc = mscEnv != "" ? mscEnv : `${root}/msc`;
	const at = `${root}/out/solanaFramesAreStd${mode == "" ? "Debug" : "Release"}`;
	removeAll(at);
	ensureDir(at);
	const args = ["build", `${root}/examples/escrow/program.ms`, "--os=solana", "--emit=c", "--output=p"];
	if (mode != "") args.push(mode);
	const r = execFileResult(msc, args, at);
	if (r.exitCode != 0) return "error: " + r.errorOutput;
	let all = "";
	for (const dir of readDir(`${at}/out`)) {
		for (const file of readDir(`${at}/out/${dir}`)) {
			if (!file.endsWith(".c")) continue;
			const text = readFile(`${at}/out/${dir}/${file}`);
			if (text.ok) all += text.value;
		}
	}
	return all == "" ? "error: no C emitted" : all;
}

function count(text: string, part: string): int32 {
	return text.split(part).length - 1;
}

function framesProblem(c: string): string {
	if (c.startsWith("error:")) return c;
	if (!c.contains("msSolInvokeMetas__SstdZsolanaZkernelOcms") || !c.contains("findCanonicalStaged__SstdZsolanaZsimulatorU53eedsOms")) return "the program's C does not define the std frames";
	for (const gone of ["msSolInvokeMetas(", "msSolFindCanonicalStaged(", "msSolHashIsStaged(", "msSolSeedStageInPlace(", "msSolDeriveAddress(", "msSolFindAddress("]) {
		if (count(c, ` ${gone}`) + count(c, `(${gone}`) != 0) return `the program still calls the header's ${gone}`;
	}
	if (count(c, "words_1_;") + count(c, "infoWords_1_;") == 0) return "no frame is declared without a zero store";
	return "";
}

test "solanaFramesAreStd: a program built --release calls the std frames" {
	assert framesProblem(programC("--release")) == "";
}

test "solanaFramesAreStd: a program built with the default mode calls the std frames" {
	assert framesProblem(programC("")) == "";
}

test "solanaFramesAreStd: the header holds no frame shim" {
	const header = readFile(`${cwd()}/runtime/solana/solana.h`);
	assert header.ok;
	const text = header.ok ? header.value : "";
	for (const gone of ["msSolInvokeMetas", "msSolDeriveAddress", "msSolFindAddress", "msSolFindExpected", "msSolFindCanonical", "msSolSeedStageInPlace", "msSolHashIsStaged", "MS_SOL_FLAT"]) assert !text.contains(gone), `runtime/solana/solana.h still holds ${gone}`;
}
