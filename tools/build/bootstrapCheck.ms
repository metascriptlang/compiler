import { chmod, ensureDir, readFileBytes, remove, writeFile, writeFileBytes } from "std/fs";
import { dirname, join } from "std/fs/path";
import { argv, cwd, execFileCapture, exit } from "std/process";

function generation(path: string): Result<Buffer, string> {
	const read = readFileBytes(path);
	if (!read.ok) {
		return Result.err(`cannot read '${path}': ${read.error.message}`);
	}
	if (read.value.length == 0) return Result.err(`empty compiler '${path}'`);
	return Result.ok(read.value);
}

function sameBytes(gen2: Buffer, otherPath: string): Result<boolean, string> {
	const other = try generation(otherPath);
	return Result.ok(Buffer.compare(gen2, other) == 0);
}

function buildGen3(next: string[], gen2Path: string): Result<string, string> {
	const gen3Path = join(cwd(), `out/stage3${gen2Path.endsWith(".exe") ? ".exe" : ""}`);
	ensureDir(dirname(gen3Path));
	remove(gen3Path);
	const built = execFileCapture(next[0], next.slice(1).concat([`--output=${gen3Path}`]));
	if (!built.ok) {
		const lines = `${built.error.output}${built.error.errorOutput}`.split("\n");
		console.log(lines.slice(Math.max(0, lines.length - 40)).join("\n"));
		return Result.err(`gen3 build failed (exit ${built.error.exitCode})`);
	}
	return Result.ok(gen3Path);
}

function publishCandidate(
	gen1Path: string,
	gen2Path: string,
	next: string[],
	output: string,
): Result<string, string> {
	const gen2 = try generation(gen2Path);
	let fixedPoint = "gen2 = gen1";
	if (!(try sameBytes(gen2, gen1Path))) {
		const gen3Path = try buildGen3(next, gen2Path);
		if (!(try sameBytes(gen2, gen3Path))) {
			return Result.err(
				"no fixed point after 3 generations (gen2 and gen3 differ)",
			);
		}
		fixedPoint = "gen3 = gen2";
	}
	const written = writeFileBytes(output, gen2.subarray(0, gen2.length));
	if (!written.ok) {
		return Result.err(`cannot write '${output}': ${written.error.message}`);
	}
	const executable = chmod(output, 0o755);
	if (!executable.ok) {
		return Result.err(
			`cannot make '${output}' executable: ${executable.error.message}`,
		);
	}
	return Result.ok(fixedPoint);
}

function compareFiles(
	firstPath: string,
	secondPath: string,
): Result<void, string> {
	const first = try generation(firstPath);
	if (try sameBytes(first, secondPath)) return Result.ok(null);
	return Result.err(`'${firstPath}' and '${secondPath}' differ`);
}

function run(): void {
	if (argv.length == 4 && argv[1] == "--compare") {
		const compared = compareFiles(argv[2], argv[3]);
		if (compared.ok) return;
		console.error(`FAIL self-host: ${compared.error}`);
		exit(1);
	}
	const next: string[] = [];
	const paths: string[] = [];
	for (const arg of argv.slice(1)) {
		if (arg.startsWith("--next=")) next.push(arg.substring(7));
		else paths.push(arg);
	}
	if (paths.length != 3 || next.length == 0) {
		console.error("usage: bootstrapCheck --next=COMPILER --next=ARG... GEN1 GEN2 CANDIDATE");
		console.error("       bootstrapCheck --compare GEN2 GEN3");
		exit(2);
	}
	const started = performance.now();
	const output = paths[2];
	const result = publishCandidate(paths[0], paths[1], next, output);
	if (result.ok) {
		console.log(`gate: self-host ${result.value} (byte-identical fixed point)`);
	} else {
		console.log(`FAIL self-host: ${result.error}`);
		const empty = writeFile(output, "");
		if (!empty.ok) {
			throw new Error(`cannot clear '${output}': ${empty.error.message}`);
		}
	}
	const secs = Math.floor((performance.now() - started) / 1000);
	console.log(`\nSECS=${secs}\nRC=${result.ok ? 0 : 1}\nEND`);
}

when (!testBuild) {
	run();
}
