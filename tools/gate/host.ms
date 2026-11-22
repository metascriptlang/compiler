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

function kilobytes(meminfo: string, key: string): number {
	let found: number = 0;
	for (const line of meminfo.split("\n")) {
		if (!line.startsWith(key)) continue;
		const f = fields(line);
		found = f.length > 1 ? f[1].parseFloat() : 0;
	}
	return found;
}

export function ramRoom(meminfo: string, jobKb: number, young: number): boolean {
	return kilobytes(meminfo, "MemAvailable") - jobKb * (1 + young) >= kilobytes(meminfo, "MemTotal") / 10;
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

test "another tier starts only while a tenth of the RAM stays free past each young tier's peak" {
	const meminfo = "MemTotal:       100000000 kB\nMemFree:         1000 kB\nMemAvailable:   21000000 kB\n";
	assert ramRoom(meminfo, TEST_JOB_KB, 0);
	assert ramRoom(meminfo, TEST_JOB_KB, 2);
	assert !ramRoom(meminfo, TEST_JOB_KB, 3);
}
