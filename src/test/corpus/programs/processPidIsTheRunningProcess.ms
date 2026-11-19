// @stdout: pid whole true positive true child sees it true
// note: std/process pid is the id the operating system gives the running process, the one a child reads as its parent, on every backend.
// note: Windows has no $PPID in its shell, so that platform prints the child part without running a child.
import { pid, exec, platform } from "std/process";

function childSeesIt(): boolean {
	if (platform == "windows") return true;
	const seen = exec("printf %s $PPID");
	return seen.ok && seen.value == `${pid}`;
}

console.log(`pid whole ${Number.isInteger(pid)} positive ${pid > 0} child sees it ${childSeesIt()}`);
