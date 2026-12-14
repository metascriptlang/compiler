import { env } from "std/process";
import { DefineTable, definedValue, createDefineTable } from "../defines";
import { isCaptureKey, runCapture } from "../../raiser/processCapture";

let _sink: (key: string, isValue: boolean) => void = (key: string, isValue: boolean): void => {};
let _installed = false;
let _processRuns = 0;
// A capture a build's bind ran to compare, handed to the first compile-time call of the same run in that build.
const _boundRuns = new HashMap<string, string>();
// A capture a compile-time call just ran, read back by a sink that meets its key for the first time.
const _justRan = new HashMap<string, string>();
let _recorded = 0;

export function compileTimeReadCount(): int32 {
	return _recorded;
}

export function installCompileTimeReadSink(sink: ((key: string, isValue: boolean) => void) | null): ((key: string, isValue: boolean) => void) | null {
	const outer = _installed ? _sink : null;
	_installed = sink != null;
	if (sink != null) _sink = sink;
	return outer;
}

export function recordCompileTimeRead(path: string): void {
	_recorded += 1;
	if (_installed) _sink(path, false);
}

export function recordCompileTimeEnv(name: string): void {
	_recorded += 1;
	if (_installed) _sink(`env:${name}`, true);
}

export function recordCompileTimeDefine(name: string): void {
	_recorded += 1;
	if (_installed) _sink(`define:${name}`, true);
}

export function recordCompileTimeProcess(): void {
	_recorded += 1;
	if (_installed) _sink("process", true);
}

// A capture of a process whose arguments name it whole: the build compares its result, so what read it stays current while
// the same run prints the same. The run a bind made to compare serves the first call of this build.
export function runCompileTimeCapture(key: string, run: () => string): string {
	const bound = _boundRuns.get(key);
	_boundRuns.delete(key);
	_recorded += 1;
	const value = bound != null ? bound : run();
	_justRan.set(key, value);
	if (_installed) _sink(key, true);
	_justRan.delete(key);
	return value;
}

// A graph check starts from no bound runs, so a run from an earlier build never serves this one.
export function startCompileTimeCaptures(): void {
	_boundRuns.clear();
}

export function compileTimeValueNow(key: string, defines: DefineTable): string {
	if (key.startsWith("env:")) return env.get(key.slice(4, key.length));
	if (key.startsWith("define:")) return definedValue(defines, key.slice(7, key.length));
	if (key == "process") {
		_processRuns += 1;
		return `${_processRuns}`;
	}
	if (isCaptureKey(key)) {
		const ran = _justRan.get(key);
		if (ran != null) return ran;
		const value = runCapture(key);
		_boundRuns.set(key, value);
		return value;
	}
	throw new Error(`internal: '${key}' names no compile-time value`);
}

test "a read reaches the installed sink, and restoring the outer one routes later reads back to it" {
	const outerSeen: string[] = [];
	const innerSeen: string[] = [];
	const entry = installCompileTimeReadSink((p: string, isValue: boolean): void => { outerSeen.push(p); });
	const outer = installCompileTimeReadSink((p: string, isValue: boolean): void => { innerSeen.push(p); });
	recordCompileTimeRead("/p/a.txt");
	installCompileTimeReadSink(outer);
	recordCompileTimeRead("/p/b.txt");
	installCompileTimeReadSink(entry);
	recordCompileTimeRead("/p/c.txt");
	assert innerSeen.join(",") == "/p/a.txt", innerSeen.join(",");
	assert outerSeen.join(",") == "/p/b.txt", outerSeen.join(",");
}

test "a process run reads back another value every time, so what read it is never current" {
	assert compileTimeValueNow("process", createDefineTable()) != compileTimeValueNow("process", createDefineTable());
}

test "a capture reads back the run's result, and the run a bind made serves the next call once" {
	const key = `capture:${"probe".length}:probe`;
	const seen: string[] = [];
	const outer = installCompileTimeReadSink((k: string, isValue: boolean): void => { seen.push(`${k}=${compileTimeValueNow(k, createDefineTable())}`); });
	assert runCompileTimeCapture(key, (): string => "first") == "first";
	_boundRuns.set(key, "bound");
	assert runCompileTimeCapture(key, (): string => "second") == "bound";
	assert runCompileTimeCapture(key, (): string => "third") == "third";
	installCompileTimeReadSink(outer);
	assert seen.join(",") == `${key}=first,${key}=bound,${key}=third`, seen.join(",");
}
