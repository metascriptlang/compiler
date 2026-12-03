import { env } from "std/process";
import { getParserDefines } from "../../parser/context";
import { definedValue } from "../defines";

let _sink: (key: string, isValue: boolean) => void = (key: string, isValue: boolean): void => {};
let _installed = false;
let _processRuns = 0;

export function installCompileTimeReadSink(sink: ((key: string, isValue: boolean) => void) | null): ((key: string, isValue: boolean) => void) | null {
	const outer = _installed ? _sink : null;
	_installed = sink != null;
	if (sink != null) _sink = sink;
	return outer;
}

export function recordCompileTimeRead(path: string): void {
	if (_installed) _sink(path, false);
}

export function recordCompileTimeEnv(name: string): void {
	if (_installed) _sink(`env:${name}`, true);
}

export function recordCompileTimeDefine(name: string): void {
	if (_installed) _sink(`define:${name}`, true);
}

export function recordCompileTimeProcess(): void {
	if (_installed) _sink("process", true);
}

export function compileTimeValueNow(key: string): string {
	if (key.startsWith("env:")) return env.get(key.slice(4, key.length));
	if (key.startsWith("define:")) return definedValue(getParserDefines(), key.slice(7, key.length));
	if (key == "process") {
		_processRuns += 1;
		return `${_processRuns}`;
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
	assert compileTimeValueNow("process") != compileTimeValueNow("process");
}
