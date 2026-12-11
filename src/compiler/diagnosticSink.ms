import { exit, env } from "std/process";
import { appendFile } from "std/fs";
import { writeStderr } from "std/io";

// MSC_DIAGNOSTICS=<file> appends this run's toolchain output there instead of writing it to stderr,
// so the program a `msc run` starts is the only writer of stderr.
export function writeToolchainLine(line: string): void {
	const sink = env.get("MSC_DIAGNOSTICS");
	if (sink == "") {
		writeStderr(line + "\n");
		return;
	}
	const written = appendFile(sink, line + "\n");
	if (!written.ok) {
		writeStderr(`error: cannot write the diagnostic to MSC_DIAGNOSTICS='${sink}': ${written.error.message}\n`);
		exit(1);
	}
}
