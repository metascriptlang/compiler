import { execFile, env, platform } from "std/process";

const ON_WINDOWS = platform == "windows";

// The shell of the host: a program that exits with the code its one argument names, which holds a space.
function shellPath(): string {
	if (!ON_WINDOWS) return "/bin/sh";
	const root = env.get("SystemRoot");
	return (root != "" ? root.replaceAll("\\", "/") : "C:/Windows") + "/System32/cmd";
}

function shellArgs(code: number): string[] {
	return ON_WINDOWS ? ["/c", `exit ${code}`] : ["-c", `exit ${code}`];
}

test "execFile runs a program named by a path without its .exe on Windows, by its path on POSIX, and gives its exit code" {
	assert execFile(shellPath(), shellArgs(7)) == 7;
	assert execFile(shellPath(), shellArgs(0)) == 0;
}

test "execFile runs a program named by its bare name and gives its exit code" {
	assert execFile(ON_WINDOWS ? "cmd" : "sh", shellArgs(5)) == 5;
}

test "execFile gives -1 for a program that does not exist" {
	assert execFile(shellPath() + "NoSuchProgram", shellArgs(0)) == -1;
}

test "execFile gives 128 plus the signal for a program a signal ended on POSIX" {
	if (ON_WINDOWS) return;
	assert execFile("/bin/sh", ["-c", "kill -9 $$"]) == 137;
}
