import { execFileCapture, spawn, ChildProcess, ChildStream, platform } from "std/process";

export interface Job {
	name: string;
	program: string;
	args: string[];
	cwd: string;
	environment: Record<string, string> | null;
	limitSecs: number;
}

export interface Ended {
	name: string;
	code: number;
	output: string;
	secs: number;
}

interface Running {
	job: Job;
	child: ChildProcess;
	output: string;
	startedAt: number;
}

export const TIMED_OUT = 124;
export const NOT_STARTED = 127;

function start(job: Job): Result<ChildProcess, string> {
	const ownGroup = platform != "windows";
	const variables = job.environment;
	const child = variables == null
		? spawn(job.program, job.args, { cwd: job.cwd, mergeStderr: true, ownProcessGroup: ownGroup })
		: spawn(job.program, job.args, { cwd: job.cwd, mergeStderr: true, ownProcessGroup: ownGroup, env: variables });
	if (!child.ok) return Result.err(child.error.message);
	child.value.closeStdin();
	return Result.ok(child.value);
}

function pump(r: Running, timeoutMs: int32): boolean {
	const chunk = r.child.read(ChildStream.Stdout, timeoutMs);
	if (!chunk.ok) return false;
	r.output += chunk.value.data;
	return chunk.value.ended;
}

function settle(r: Running): Ended {
	const status = r.child.wait(60000);
	r.child.close();
	const code = !status.ok ? 1 : status.value.signal != 0 ? 128 + status.value.signal : status.value.code;
	return { name: r.job.name, code: code as number, output: r.output, secs: Math.floor((performance.now() - r.startedAt) / 1000) };
}

function stopTree(child: ChildProcess): void {
	if (platform == "windows") execFileCapture("taskkill", ["/T", "/F", "/PID", `${child.pid}`], "");
	child.kill();
}

function expire(r: Running): Ended {
	stopTree(r.child);
	r.child.close();
	const shown = [r.job.program].concat(r.job.args).join(" ");
	return { name: r.job.name, code: TIMED_OUT, output: `${r.output}\nTIMEOUT after ${r.job.limitSecs}s, process tree killed: ${shown}\n`, secs: r.job.limitSecs };
}

export function runJobs(jobs: Job[], slots: number, room: (next: Job, startedAt: number[]) => boolean, ended: (job: Ended) => void): void {
	const waiting = jobs.slice();
	const running: Running[] = [];
	while (waiting.length > 0 || running.length > 0) {
		let moved = false;
		while (waiting.length > 0 && running.length < slots) {
			const startedAt = running.map((r: Running): number => r.startedAt);
			let at = waiting.findIndex((next: Job): boolean => room(next, startedAt));
			if (at < 0 && running.length > 0) break;
			if (at < 0) at = 0;
			const job = waiting[at];
			waiting.splice(at, 1);
			const child = start(job);
			moved = true;
			if (!child.ok) {
				ended({ name: job.name, code: NOT_STARTED, output: `cannot start ${job.program}: ${child.error}\n`, secs: 0 });
				continue;
			}
			running.push({ job, child: child.value, output: "", startedAt: performance.now() });
		}
		for (let i = running.length - 1; i >= 0; i -= 1) {
			const r = running[i];
			const expired = r.job.limitSecs > 0 && performance.now() - r.startedAt > r.job.limitSecs * 1000;
			if (!pump(r, 0) && !expired) continue;
			running.splice(i, 1);
			ended(expired ? expire(r) : settle(r));
			moved = true;
		}
		if (!moved && running.length > 0) pump(running[0], 50);
	}
}

function sh(name: string, script: string, limitSecs: number = 30): Job {
	return { name, program: "sh", args: ["-c", script], cwd: "", environment: null, limitSecs };
}

const killedByTerm = platform == "windows" ? 15 * 256 : 143;

function always(next: Job, startedAt: number[]): boolean {
	return true;
}

test "every job ends once with its output and its exit code" {
	const seen: string[] = [];
	runJobs([sh("a", "echo one; echo two >&2"), sh("b", "exit 3"), sh("c", "printf x")], 2, always, (e: Ended): void => { seen.push(`${e.name} ${e.code} ${e.output.trim().split("\n").join("+")}`); });
	assert seen.slice().sort().join("|") == "a 0 one+two|b 3 |c 0 x";
}

test "no more jobs run at once than there are slots" {
	const order: string[] = [];
	runJobs([sh("slow", "sleep 1; echo slow"), sh("fast", "echo fast")], 1, always, (e: Ended): void => { order.push(e.name); });
	assert order.join(",") == "slow,fast";
}

test "a job waits while there is no room, and one job always runs" {
	const order: string[] = [];
	let asked = 0;
	runJobs([sh("first", "sleep 1; echo first"), sh("second", "echo second")], 4, (next: Job, startedAt: number[]): boolean => { asked += 1; return false; }, (e: Ended): void => { order.push(e.name); });
	assert order.join(",") == "first,second";
	assert asked > 0;
}

test "a job past its limit is killed with what it started, and says so" {
	const seen: Ended[] = [];
	runJobs([sh("stuck", "echo began; sleep 30 & wait", 1)], 1, always, (e: Ended): void => { seen.push(e); });
	assert seen.length == 1 && seen[0].code == TIMED_OUT;
	assert seen[0].output.startsWith("began\n") && seen[0].output.includes("TIMEOUT after 1s, process tree killed: sh -c echo began; sleep 30 & wait");
}

test "a job killed by a signal ends as a shell names it, and a program that is not there is named" {
	const seen: string[] = [];
	runJobs([sh("killed", "kill -TERM $$"), { name: "absent", program: "/no/such/program", args: [], cwd: "", environment: null, limitSecs: 5 }], 2, always, (e: Ended): void => { seen.push(`${e.name} ${e.code}`); });
	assert seen.slice().sort().join("|") == `absent 127|killed ${killedByTerm}`;
}

test "a job with no room does not hold back the one behind it" {
	const order: string[] = [];
	runJobs([sh("first", "sleep 1; echo first"), sh("held", "echo held"), sh("free", "echo free")], 4, (next: Job, startedAt: number[]): boolean => next.name != "held", (e: Ended): void => { order.push(e.name); });
	assert order.join(",") == "free,first,held";
}
