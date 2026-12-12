// A process run at compile time whose arguments name it whole: its key says how to run it again, and its result
// is one text a later build compares with what the same run prints then.

import { exec, execFileResult, platform } from "std/process";
import { captureShell, captureArgv } from "std/process/native";
import { ProcessErrorKind } from "std/process/errors";
import { ExecFileResult } from "std/process/outcome";

export const CAPTURE_PREFIX = "capture:";

function lengthPrefixed(texts: string[]): string {
	let out = "";
	for (const text of texts) out += `${text.length}:${text}`;
	return out;
}

function lengthPrefixedOf(text: string): string[] {
	const out: string[] = [];
	let at = 0;
	while (at < text.length) {
		const colon = text.indexOf(":", at);
		if (colon < 0) throw new Error(`internal: '${text}' is not a length-prefixed list`);
		const length = parseInt(text.slice(at, colon)) as int32;
		out.push(text.slice(colon + 1, colon + 1 + length));
		at = colon + 1 + length;
	}
	return out;
}

export function captureKey(kind: string, args: string[]): string {
	return CAPTURE_PREFIX + lengthPrefixed([kind, ...args]);
}

export function isCaptureKey(key: string): boolean {
	return key.startsWith(CAPTURE_PREFIX);
}

export function encodeCapture(r: ExecFileResult): string {
	return lengthPrefixed([r.started ? "1" : "0", r.pipeOk ? "1" : "0", `${r.exitCode}`, `${r.signal}`, `${r.startErrno}`, r.output, r.errorOutput]);
}

export function decodeCapture(text: string): ExecFileResult {
	const f = lengthPrefixedOf(text);
	if (f.length != 7) throw new Error(`internal: a compile-time process result has ${f.length} fields, not 7`);
	return { started: f[0] == "1", pipeOk: f[1] == "1", exitCode: parseInt(f[2]) as int64, signal: parseInt(f[3]) as int32, startErrno: parseInt(f[4]) as int32, output: f[5], errorOutput: f[6] };
}

function shellOutcome(command: string): ExecFileResult {
	const r = exec(command);
	if (r.ok) return { started: true, pipeOk: true, exitCode: 0, signal: 0, startErrno: 0, output: r.value, errorOutput: "" };
	const e = r.error;
	return { started: e.kind != ProcessErrorKind.SpawnFailed, pipeOk: e.kind != ProcessErrorKind.PipeError, exitCode: e.exitCode, signal: e.signal as int32, startErrno: 0, output: e.output, errorOutput: e.errorOutput };
}

// Runs the process a key names and returns its encoded result.
export function runCapture(key: string): string {
	const f = lengthPrefixedOf(key.slice(CAPTURE_PREFIX.length, key.length));
	const kind = f[0];
	if (kind == "exec") return encodeCapture(shellOutcome(f[1]));
	if (kind == "captureShell") return encodeCapture(captureShell(f[1]));
	if (kind == "execFileResult") return encodeCapture(execFileResult(f[1], f.slice(3, f.length), f[2]));
	if (kind == "captureArgv") return encodeCapture(captureArgv(f[1], f.slice(3, f.length), f[2]));
	throw new Error(`internal: '${kind}' names no compile-time process run`);
}

test "a capture key and a result read back as written, with separators inside the texts" {
	const key = captureKey("execFileResult", ["/bin/sh", "/tmp/a:b", "-c", "echo 1:2"]);
	assert isCaptureKey(key);
	const r: ExecFileResult = { started: true, pipeOk: false, exitCode: 3, signal: 0, startErrno: 2, output: "a:b\n9:", errorOutput: "" };
	const back = decodeCapture(encodeCapture(r));
	assert back.started && !back.pipeOk && back.exitCode == 3 && back.startErrno == 2;
	assert back.output == "a:b\n9:" && back.errorOutput == "";
}

test "running a key again reads the same process output" {
	if (platform == "windows") return;
	const key = captureKey("execFileResult", ["/bin/sh", "", "-c", "printf same"]);
	assert decodeCapture(runCapture(key)).output == "same";
	assert runCapture(key) == runCapture(key);
}
