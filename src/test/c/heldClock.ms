import { builtModuleC } from "../helpers";
import { execFileResult, cwd, env } from "std/process";
import { readFile, writeFile, ensureDir, removeAll } from "std/fs";

const holds = `import { holdClock, advanceClock, releaseClock } from "std/clock";
holdClock(0);
advanceClock(1);
releaseClock();`;

const reads = `console.log(performance.now() > 0, Date.now() > 0);`;

let debugLines: string[] | null = null;

function debugRun(): string[] {
	if (debugLines != null) return debugLines!;
	const root = cwd();
	const mscEnv = env.get("MSC");
	const msc = mscEnv != "" ? mscEnv : `${root}/msc`;
	const at = `${root}/out/heldClock/debugRun`;
	removeAll(at);
	ensureDir(at);
	const fixture = readFile(`${root}/src/test/c/heldClockProgram.ms`);
	if (!fixture.ok) return ["error: src/test/c/heldClockProgram.ms is unreadable"];
	writeFile(`${at}/heldClockProgram.ms`, fixture.value);
	const r = execFileResult(msc, ["run", `${at}/heldClockProgram.ms`], at);
	const lines = r.exitCode == 0 ? r.output.split("\n") : [`exit ${r.exitCode}: ${r.errorOutput}`];
	debugLines = lines;
	return lines;
}

function debugLine(prefix: string): string {
	for (const line of debugRun()) {
		if (line.startsWith(prefix)) return line;
	}
	return `no line '${prefix}' in: ${debugRun().join(" | ")}`;
}

test "heldClock: a 3500 ms advance fires a 1000 ms interval at 1000, 2000 and 3000 and stops at 3500" {
	assert debugLine("interval:") == "interval: 1000,2000,3000 then 3500";
}

test "heldClock: an awaited sleep resumes at its own due time" {
	assert debugLine("sleep:") == "sleep: 250,500";
}

test "heldClock: Date.now() and new Date() read the epoch named at hold plus the time advanced" {
	assert debugLine("date:") == "date: 0 600 600";
}

test "heldClock: timers due at one time fire in arm order, a re-armed interval after the timers armed before it" {
	assert debugLine("order:") == "order: y x z y";
}

test "heldClock: work due before the hold waits for the first advance and fires at the held time" {
	assert debugLine("armed before the hold:") == "armed before the hold: waited true, fired at the held time true";
}

test "heldClock: one advance refuses past 4096 firings of a timer that re-arms at its own due time" {
	assert debugLine("limit:") == "limit: advanceClock: refused: 4096 timers fired in one advance and another is due after 4096";
	assert debugLine("limit drained:") == "limit drained: 4097";
}

test "heldClock: giving the clock back never moves performance.now() earlier than the held clock stood" {
	assert debugLine("release never earlier:") == "release never earlier: true";
}

test "heldClock: a hold refuses a second hold, and an advance or a release without a hold" {
	const refused: string[] = [];
	for (const line of debugRun()) if (line.startsWith("refused: ")) refused.push(line);
	assert refused.length == 4;
	assert refused[0] == "refused: advanceClock: the clock is not held; call holdClock first";
	assert refused[1] == "refused: releaseClock: the clock is not held; call holdClock first";
	assert refused[2] == "refused: holdClock: the clock is already held";
	assert refused[3].startsWith("refused: advanceClock: the time must be a finite number");
}

test "heldClock: a spawn task and an actor keep the wall clock while the home loop's clock is held" {
	assert debugLine("wall:") == "wall: home false, spawn task true, actor true, home still true";
}

test "heldClock: a release or a danger build refuses each held-clock call by name, a debug build takes them" {
	for (const mode of ["--release", "--danger"]) {
		const c = builtModuleC("heldClock", "holds", holds, [mode]);
		for (const call of ["holdClock", "advanceClock", "releaseClock"]) {
			assert c.includes(`${call}: the held clock is a debug build's`);
		}
	}
	assert !builtModuleC("heldClock", "holds", holds, []).startsWith("error: ");
}

test "heldClock: a release or a danger build reads performance.now() and Date.now() from the OS, with no held-clock call" {
	for (const unit of ["performanceZindex", "dateZindex"]) {
		const debug = builtModuleC("heldClock", "reads", reads, [], unit);
		assert debug.includes("msClockPerformanceNow") || debug.includes("msClockDateNow");
		for (const mode of ["--release", "--danger"]) {
			const c = builtModuleC("heldClock", "reads", reads, [mode], unit);
			assert !c.startsWith("error: ");
			assert !c.includes("msClock");
		}
	}
}
