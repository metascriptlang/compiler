export const TEST_JOB_KB = 3500 * 1024;

function positiveInteger(text: string): number {
	if (text == "") return -1;
	let n: number = 0;
	for (let i = 0; i < text.length; i++) {
		const c = text.charCodeAt(i);
		if (c < 48 || c > 57) return -1;
		n = n * 10 + (c - 48);
	}
	return n > 0 ? n : -1;
}

export function capJobs(jobs: number, caps: string[]): Result<number, string> {
	let least: number = jobs;
	for (const cap of caps) {
		if (cap == "") continue;
		const n = positiveInteger(cap);
		if (n < 0) return Result.err(`worker limit must be a positive integer: '${cap}'`);
		if (least > n) least = n;
	}
	return Result.ok(least);
}

export function shareOfCores(cores: number, gates: number, parts: number): number {
	const share = Math.floor(Math.floor(cores / Math.max(1, gates)) / parts);
	return share >= 1 ? share : 1;
}

function fields(line: string): string[] {
	return line.trim().split(" ").filter((f: string): boolean => f != "");
}

function statTimes(line: string): number[] {
	const f = fields(line);
	let total: number = 0;
	for (let k = 1; k < f.length; k++) total += f[k].parseFloat();
	const idle = f.length > 4 ? f[4].parseFloat() + (f.length > 5 ? f[5].parseFloat() : 0) : 0;
	return [idle, total];
}

export function idleBetween(first: string, second: string): number {
	const a = statTimes(first);
	const b = statTimes(second);
	return b[1] == a[1] ? 0 : 100 * (b[0] - a[0]) / (b[1] - a[1]);
}

export function idleOfTop(text: string): number {
	let idle: number = 0;
	for (const line of text.split("\n")) {
		if (!line.startsWith("CPU usage")) continue;
		const f = fields(line);
		idle = f.length > 6 ? f[6].parseFloat() : 0;
	}
	return idle;
}

export function freeCores(idle: number, cores: number): string {
	return (idle * cores / 100).toFixed(1);
}

function kilobytes(meminfo: string, key: string): number | null {
	let found: number | null = null;
	for (const line of meminfo.split("\n")) {
		if (!line.startsWith(key)) continue;
		const f = fields(line);
		found = f.length > 1 ? f[1].parseFloat() : 0;
	}
	return found;
}

export function roomKb(meminfo: string, owedKb: number): number {
	const available = kilobytes(meminfo, "MemAvailable") ?? kilobytes(meminfo, "MemFree") ?? 0;
	return Math.floor(available - owedKb - (kilobytes(meminfo, "MemTotal") ?? 0) / 10);
}

// msc build --emit=c --gendeps of a tier's core file peaked at 7.2 GB (2026-12-16)
export const TIER_EMIT_KB = 7000000;

export function jobsInRam(roomKb: number, jobKb: number): number {
	return Math.max(1, Math.floor(roomKb / jobKb));
}

export function ramRoom(meminfo: string, peakKb: number, owedKb: number): boolean {
	return roomKb(meminfo, owedKb) >= peakKb;
}

export function owedKb(ticketKbs: number[], heldKb: number): number {
	let owed: number = -heldKb;
	for (const kb of ticketKbs) owed += kb;
	return owed > 0 ? owed : 0;
}

// 0 when the output names no MaxRSS
export function peakKbOf(output: string): number {
	let most: number = 0;
	let at = output.indexOf("MaxRSS:");
	while (at >= 0) {
		let i = at + "MaxRSS:".length;
		let n: number = 0;
		while (i < output.length && output.charCodeAt(i) >= 48 && output.charCodeAt(i) <= 57) n = n * 10 + (output.charCodeAt(i++) - 48);
		const unit = i > at + "MaxRSS:".length && i < output.length ? output.charAt(i) : "";
		const scale = unit == "G" ? 1e9 : unit == "M" ? 1e6 : unit == "K" ? 1e3 : unit == "B" ? 1 : 0;
		if ((n + 1) * scale > most) most = (n + 1) * scale;
		at = output.indexOf("MaxRSS:", i);
	}
	return Math.floor(most / 1024);
}

export function lanePeaksKb(output: string): Map<string, number> {
	const found = new Map<string, number>();
	for (const line of output.split("\n")) {
		const at = line.indexOf("- lane ");
		if (at < 0) continue;
		const words = line.substring(at + "- lane ".length).split(" ");
		const kb = peakKbOf(line);
		if (words.length > 1 && words[1] != "reused" && kb > 0) found.set(words[0], Math.max(kb, found.get(words[0]) ?? 0));
	}
	return found;
}

test "the least of the limits holds, and a limit that is no positive integer is refused by name" {
	const least = capJobs(12, ["", "8", "010", "30"]);
	assert least.ok && least.value == 8;
	const refused = capJobs(12, ["4", "0"]);
	assert !refused.ok && refused.error == "worker limit must be a positive integer: '0'";
	const worded = capJobs(12, ["many"]);
	assert !worded.ok && worded.error == "worker limit must be a positive integer: 'many'";
}

test "a gate's share of the cores is whole and never under one" {
	assert shareOfCores(32, 1, 5) == 6;
	assert shareOfCores(32, 3, 5) == 2;
	assert shareOfCores(4, 3, 5) == 1;
	assert shareOfCores(32, 0, 5) == 6;
}

test "idle time counts idle and iowait between two readings" {
	assert idleBetween("cpu  100 0 100 700 100 0 0 0 0 0", "cpu  150 0 150 1050 150 0 0 0 0 0") == 80;
	assert freeCores(idleBetween("cpu 100 0 100 700", "cpu 150 0 150 1050"), 4) == "3.1";
	assert freeCores(80, 32) == "25.6";
	assert idleOfTop("CPU usage: 9.0% user, 9.0% sys, 82.0% idle\nx\nCPU usage: 5.26% user, 10.52% sys, 84.21% idle \n") == 84.21;
}

test "a test starts only while a tenth of the RAM stays free past its peak and what running tests still owe" {
	const meminfo = "MemTotal:       100000000 kB\nMemFree:         1000 kB\nMemAvailable:   21000000 kB\n";
	assert ramRoom(meminfo, TEST_JOB_KB, 0);
	assert ramRoom(meminfo, TEST_JOB_KB, owedKb([7000000], 0));
	assert !ramRoom(meminfo, TEST_JOB_KB, owedKb([7000000, 1000000], 0));
	assert ramRoom(meminfo, TEST_JOB_KB, owedKb([7000000, 1000000], 6000000));
	assert owedKb([1000], 5000) == 0;
	assert roomKb(meminfo, 0) == 11000000 && roomKb(meminfo, owedKb([7000000, 1000000], 0)) == 3000000 && roomKb(meminfo, 12000000) == -1000000;
}

test "on Windows, whose meminfo has no MemAvailable, MemFree is the RAM a test may take" {
	const windows = "MemTotal:       100000000 kB\nMemFree:        21000000 kB\nSwapTotal:      11611128 kB\n";
	assert ramRoom(windows, TEST_JOB_KB, 0);
	assert !ramRoom(windows, TEST_JOB_KB, owedKb([7000000, 1000000], 0));
}

test "as many tier emits start as the RAM holds, and one on a host that holds none" {
	assert jobsInRam(80 * 1024 * 1024, TIER_EMIT_KB) == 11;
	assert jobsInRam(Math.floor(16 * 1024 * 1024 * 0.9), TIER_EMIT_KB) == 2;
	assert jobsInRam(0, TIER_EMIT_KB) == 1 && jobsInRam(-5, TIER_EMIT_KB) == 1;
}

test "a peak is the largest MaxRSS a build summary prints, rounded up past its whole unit" {
	assert peakKbOf("+- lane tests.handoff success 9m MaxRSS:6G\n+- msc reused 1s MaxRSS:150M") == Math.floor(7000000000 / 1024);
	assert peakKbOf("MaxRSS:900K MaxRSS:3B") == Math.floor(901000 / 1024);
	assert peakKbOf("failure") == 0 && peakKbOf("MaxRSS:G") == 0;
}

test "each lane node a summary shows run keeps its own peak, and a reused node, which ran nothing, has none" {
	const peaks = lanePeaksKb("|  +- lane hcr.0 success 4m MaxRSS:900M\n|  +- lane hcr.1 failure 2m MaxRSS:3G\n+- lane corpus reused 1ms\n+- the test binary of x success 9s MaxRSS:2G\n+- lane fmt success 1s");
	assert peaks.size == 2 && peaks.get("hcr.0") == Math.floor(901000000 / 1024) && peaks.get("hcr.1") == Math.floor(4000000000 / 1024);
}
