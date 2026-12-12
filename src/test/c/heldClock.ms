import { builtModuleC } from "../helpers";
import { execFileResult, cwd, env } from "std/process";
import { readFile, writeFile, ensureDir, removeAll } from "std/fs";

const holds = `import { holdClock, advanceClock, releaseClock, settleClock, settleClockUntil, nextTimerDueMs } from "std/clock";
holdClock(0);
advanceClock(1);
nextTimerDueMs();
settleClock(1);
settleClockUntil(1, (): boolean => true);
releaseClock();`;

const reads = `console.log(performance.now() > 0, Date.now() > 0);`;

const debugRuns = new Map<string, string[]>();

function debugRun(fixture: string = "heldClockProgram"): string[] {
	const kept = debugRuns.get(fixture);
	if (kept != null) return kept!;
	const root = cwd();
	const mscEnv = env.get("MSC");
	const msc = mscEnv != "" ? mscEnv : `${root}/msc`;
	const at = `${root}/out/heldClock/${fixture}`;
	removeAll(at);
	ensureDir(at);
	const source = readFile(`${root}/src/test/c/${fixture}.ms`);
	if (!source.ok) return [`error: src/test/c/${fixture}.ms is unreadable`];
	writeFile(`${at}/${fixture}.ms`, source.value);
	const r = execFileResult(msc, ["run", `${at}/${fixture}.ms`], at);
	const lines = r.exitCode == 0 ? r.output.split("\n") : [`exit ${r.exitCode}: ${r.errorOutput}`];
	debugRuns.set(fixture, lines);
	return lines;
}

function debugLine(prefix: string, fixture: string = "heldClockProgram"): string {
	for (const line of debugRun(fixture)) {
		if (line.startsWith(prefix)) return line;
	}
	return `no line '${prefix}' in: ${debugRun(fixture).join(" | ")}`;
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

test "heldClock: a settle with only held timers left is settled and names them held, after landing a spawn task" {
	const f = "heldClockSettleProgram";
	assert debugLine("settled with a held timer:", f) == "settled with a held timer: true [held: 1 timer waits for advanceClock]";
	assert debugLine("settled after a spawn task:", f) == "settled after a spawn task: true, landed 7 [held: 1 timer waits for advanceClock]";
}

test "heldClock: a condition that never holds returns at its wall deadline naming a spawn task or an actor's timer uncontrolled" {
	const f = "heldClockSettleProgram";
	assert debugLine("never with a spawn task:", f) == "never with a spawn task: false, waited the deadline true [held: 1 timer waits for advanceClock; uncontrolled: 1 spawn task runs on the wall clock]";
	assert debugLine("never with an actor's wall interval:", f) == "never with an actor's wall interval: false, waited the deadline true [held: 1 timer waits for advanceClock; uncontrolled: 1 timer of an actor or a timed await waits on the wall clock]; plain settle false";
}

test "heldClock: a condition is met only by the work that can run, a held timer after its advance, and settle works on the live clock" {
	const f = "heldClockSettleProgram";
	assert debugLine("condition:", f) == "condition: held timer cannot meet it true, after the advance true";
	assert debugLine("settle on the live clock:", f) == "settle on the live clock: true joined 7";
}

test "heldClock: an advance lands a spawn task a timer started before the next timer fires, through a then and an await" {
	assert debugLine("landing:", "heldClockLandingProgram") == "landing: then 7, await 7";
}

test "heldClock: an advance with no timer due on the way does not wait for a read in flight, which stays in flight" {
	const f = "heldClockInFlightProgram";
	assert debugLine("in flight before:", f) == "in flight before: held: 1 timer waits for advanceClock; blocked: 1 I/O operation is in flight";
	assert debugLine("read waits:", f) == "read waits: advanced in under a second true, timer unfired true, landed ''";
	assert debugLine("in flight after:", f) == "in flight after: held: 1 timer waits for advanceClock; blocked: 1 I/O operation is in flight";
}

test "heldClock: a timer due on the way fires after the reply of a read in flight lands" {
	assert debugLine("reply before timer:", "heldClockInFlightProgram") == "reply before timer: pong";
}

test "heldClock: the next held timer's due time skips a cleared timer, follows the advance, and is -1 with none held" {
	assert debugLine("next due:", "heldClockNextDueProgram") == "next due: before the hold -1, none held -1, in 300, after 100 in 200, after it fired -1";
}

test "heldClock: a release or a danger build refuses each held-clock call by name, a debug build takes them" {
	for (const mode of ["--release", "--danger"]) {
		const c = builtModuleC("heldClock", "holds", holds, [mode]);
		for (const call of ["holdClock", "advanceClock", "releaseClock", "settleClock", "settleClockUntil", "nextTimerDueMs"]) {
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
