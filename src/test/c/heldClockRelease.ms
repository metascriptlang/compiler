import { builtModuleC } from "../helpers";

const holds = `import { holdClock, advanceClock, releaseClock } from "std/clock";
holdClock(0);
advanceClock(1);
releaseClock();`;

const reads = `console.log(performance.now() > 0, Date.now() > 0);`;

test "heldClock: a release or a danger build refuses each held-clock call by name, a debug build takes them" {
	for (const mode of ["--release", "--danger"]) {
		const c = builtModuleC("heldClockRelease", "holds", holds, [mode]);
		for (const call of ["holdClock", "advanceClock", "releaseClock"]) {
			assert c.includes(`${call}: the held clock is a debug build's`);
		}
	}
	assert !builtModuleC("heldClockRelease", "holds", holds, []).startsWith("error: ");
}

test "heldClock: a release or a danger build reads performance.now() and Date.now() from the OS, with no held-clock call" {
	for (const unit of ["performanceZindex", "dateZindex"]) {
		const debug = builtModuleC("heldClockRelease", "reads", reads, [], unit);
		assert debug.includes("msClockPerformanceNow") || debug.includes("msClockDateNow");
		for (const mode of ["--release", "--danger"]) {
			const c = builtModuleC("heldClockRelease", "reads", reads, [mode], unit);
			assert !c.startsWith("error: ");
			assert !c.includes("msClock");
		}
	}
}
