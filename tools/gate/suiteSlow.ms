import { plain, timedOf } from "./verdict";

export const SUITE_SLOW = "tools/gate/suiteSlow.txt";
const SLOW_MS = 500;
export const SLOW_RUNS = 30;
export const RECENT_GATES = 200;
const WHOLE_ROWS = 6000;
const MASS_REDS = 20;

export function slowEntries(text: string): string[] {
	return text.split("\n").map((line: string): string => line.trim()).filter((line: string): boolean => line != "" && !line.startsWith("#"));
}

export function malformedEntry(entries: string[]): string | null {
	const bad = entries.find((entry: string): boolean => entry.indexOf(" > ") <= 0);
	return bad == null ? null : `${SUITE_SLOW}: '${bad}' is not '<module> > <test name>'`;
}

export function entryModule(entry: string): string {
	const refused = malformedEntry([entry]);
	if (refused != null) throw new Error(refused);
	return entry.substring(0, entry.indexOf(" > "));
}

export interface SuiteRun {
	whole: boolean;
	entries: string[];
	ms: number[];
}

function repoRelative(file: string): string {
	const path = file.split("\\").join("/");
	let first = -1;
	for (const root of ["/src/", "/std/", "/runtime/", "/tools/"]) {
		const at = path.indexOf(root);
		if (at >= 0 && (first < 0 || at < first)) first = at;
	}
	return first < 0 ? path : path.substring(first + 1);
}

export function suiteRunOf(log: string): SuiteRun | null {
	const run: SuiteRun = { whole: true, entries: [], ms: [] };
	for (const line of log.split("\n")) {
		if (line.startsWith("TESTTIME\t")) {
			const timed = timedOf(line, "");
			if (timed == null) continue;
			run.entries.push(`${repoRelative(timed.file)} > ${timed.name}`);
			run.ms.push(timed.ms);
		} else if (plain(line).startsWith("skipped ") && line.includes(" listed in ")) run.whole = false;
	}
	return run.entries.length < WHOLE_ROWS ? null : run;
}

export function caughtBy(gateLog: string): string[] {
	const lines = gateLog.split("\n");
	const named: string[] = [];
	for (let i = 0; i < lines.length; i++) {
		if (!lines[i].startsWith("gate: suite ") || !lines[i].includes(" new")) continue;
		for (let j = i + 1; j < lines.length && lines[j].startsWith("  "); j++) {
			if (lines[j].startsWith("  new: ")) named.push(lines[j].substring(7));
		}
	}
	return named.length >= MASS_REDS ? [] : named;
}

function median(values: number[]): number {
	const sorted = values.slice().sort((a: number, b: number): number => a - b);
	const mid = Math.floor(sorted.length / 2);
	return sorted.length % 2 == 1 ? sorted[mid] : (sorted[mid - 1] + sorted[mid]) / 2;
}

export interface Regenerated {
	entries: string[];
	measured: number;
	carried: number;
	caught: number;
}

export function regenerated(current: string[], hosts: SuiteRun[][], caught: string[]): Regenerated {
	const slow: string[] = [];
	const seen = new Map<string, boolean>();
	let anyWhole = false;
	for (const runs of hosts) {
		const samples = new Map<string, number[]>();
		for (const run of runs) {
			if (run.whole) anyWhole = true;
			for (let i = 0; i < run.entries.length; i++) {
				const held = samples.get(run.entries[i]);
				if (held == null) samples.set(run.entries[i], [run.ms[i]]);
				else held.push(run.ms[i]);
			}
		}
		for (const entry of samples.keys()) {
			seen.set(entry, true);
			if (median(samples.get(entry)!) >= SLOW_MS && !slow.includes(entry)) slow.push(entry);
		}
	}
	const carried = anyWhole ? [] : current.filter((entry: string): boolean => !seen.has(entry));
	const names = caught.filter((red: string): boolean => red.startsWith("src/index.ms > ")).map((red: string): string => red.substring(12));
	const isCaught = (entry: string): boolean => caught.includes(entry) || names.some((name: string): boolean => entry.endsWith(name));
	const kept = slow.concat(carried).filter((entry: string): boolean => entry.startsWith("src/"));
	const entries = kept.filter((entry: string): boolean => !isCaught(entry)).sort();
	return { entries, measured: slow.length, carried: carried.length, caught: kept.length - entries.length };
}

export function listText(entries: string[], newest: string): string {
	return [
		"# The suite's slow tests: `msc test src/index.ms` at a land gate leaves these out (--tests-skip-from).",
		"# A module's entries run when the slice edits that module; all of them run with --with suite, in the full gate",
		"# and in the release.",
		`# An entry is a test whose median is ${SLOW_MS} ms or more over the last ${SLOW_RUNS} suite runs of a host that ran one of the newest`,
		`# ${RECENT_GATES} gates, less every test that named a slice's red at a gate. An entry no run measured is kept until a whole`,
		"# suite run no longer names it. Only a module under src/ is listed: a std module of the prelude keeps its tests in",
		"# every test binary, so the compiler cannot leave them out.",
		"# Written by `msc run tools/gate.ms slow <directory of the gate hosts' logs> tools/gate/suiteSlow.txt`: change it by",
		`# running that, not by hand. Newest gate read: ${newest}.`,
	].concat(entries).join("\n") + "\n";
}

function hexOf(text: string): string {
	let out = "";
	for (let i = 0; i < text.length; i++) out += (text.charCodeAt(i) + 256).toString(16).substring(1);
	return out;
}

function row(ms: number, file: string, name: string): string {
	return `TESTTIME\t${ms}\t0\t${hexOf(file)}\t${hexOf(name)}`;
}

function runOf(rows: string[], more: string[] = []): SuiteRun {
	const filler: string[] = [];
	for (let i = 0; i < WHOLE_ROWS; i++) filler.push(row(1, "/w/src/fill.ms", `t${i}`));
	return suiteRunOf(rows.concat(filler).concat(more).join("\n"))!;
}

test "an entry is a line that is neither blank nor a comment, and its module is what precedes the test name" {
	assert slowEntries("# h\n\nsrc/a.ms > one > two\r\n  src/b.ms > x  \n").join("|") == "src/a.ms > one > two|src/b.ms > x";
	assert entryModule("src/a.ms > one > two") == "src/a.ms";
	assert malformedEntry(["src/a.ms > one"]) == null;
	assert malformedEntry(["src/a.ms > one", "src/a.ms two"]) == "tools/gate/suiteSlow.txt: 'src/a.ms two' is not '<module> > <test name>'";
	assert malformedEntry(["> one"]) != null;
}

test "a suite log names its tests by repository path, is whole unless the compiler skipped a list, and a short one is no run" {
	const run = runOf([row(700, "C:\\gate\\recompiler\\std\\net\\index.cms", "connects"), row(2, "/home/le/r/src/test/x/src/a.ms", "quick")]);
	assert run.whole && run.entries[0] == "std/net/index.cms > connects" && run.ms[0] == 700 && run.entries[1] == "src/test/x/src/a.ms > quick";
	assert !runOf([], ["skipped 58 tests listed in out/gate/suite.skip"]).whole;
	assert suiteRunOf(row(700, "/w/src/a.ms", "alone")) == null;
}

test "a gate log names the suite's new reds, and a mass red names none" {
	const log = "gate: build 4m00s · 0 red · 0 known · 0 new\ngate: suite 3m02s · 2 red · 0 known · 2 new · 1/3 case\n  new: src/a.ms > one\n  new: src/index.ms > two\n  log: x\ngate: tests 7m15s · 1 red · 0 known · 1 new\n  new: src/test/c/a.ms > three\n";
	assert caughtBy(log).join("|") == "src/a.ms > one|src/index.ms > two";
	const mass: string[] = ["gate: suite 3m02s · 20 red · 0 known · 20 new"];
	for (let i = 0; i < MASS_REDS; i++) mass.push(`  new: src/a.ms > t${i}`);
	assert caughtBy(mass.join("\n")).length == 0;
}

test "the list is the tests slow on a host, less the caught ones; an unmeasured entry stays until a whole run misses it" {
	const slowOnOne = [runOf([row(400, "/w/src/a.ms", "edge"), row(900, "/w/src/b.ms", "slow")]), runOf([row(600, "/w/src/a.ms", "edge"), row(900, "/w/src/b.ms", "slow")])];
	const other = [runOf([row(100, "/w/src/a.ms", "edge"), row(100, "/w/src/b.ms", "slow"), row(800, "/w/src/c.ms", "caught"), row(800, "/w/src/d.ms", "old form"), row(800, "/w/std/core/a.cms", "in std")])];
	const made = regenerated(["src/gone.ms > deleted"], [slowOnOne, other], ["src/c.ms > caught", "src/index.ms > old form"]);
	assert made.entries.join("|") == "src/a.ms > edge|src/b.ms > slow" && made.measured == 5 && made.carried == 0 && made.caught == 2;
	const skipping = [runOf([row(900, "/w/src/b.ms", "slow")], ["skipped 1 tests listed in out/gate/suite.skip"])];
	const kept = regenerated(["src/a.ms > edge", "src/b.ms > slow"], [skipping], []);
	assert kept.entries.join("|") == "src/a.ms > edge|src/b.ms > slow" && kept.carried == 1;
	assert regenerated(["src/b.ms > slow"], [[runOf([row(3, "/w/src/b.ms", "slow")])]], []).entries.length == 0;
	assert listText(["src/a.ms > edge"], "2026-12-10").endsWith(". Newest gate read: 2026-12-10.\nsrc/a.ms > edge\n");
}
