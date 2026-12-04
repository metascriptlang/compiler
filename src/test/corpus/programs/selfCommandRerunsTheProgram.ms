// note: std/process selfCommand is the command that starts this same program again, so a child it starts runs the program's own `child` branch on every backend; argv[0] stays the program as the backend names it.
// @stdout: exit 3
// @stdout: child alpha beta marker
import { argv, selfCommand, execFileResult, exit } from "std/process";

if (argv.length > 1 && argv[1] == "child") {
	console.log(`child ${argv.slice(2).join(" ")} marker`);
	exit(3);
}

const self = selfCommand();
const run = execFileResult(self[0], [...self.slice(1), "child", "alpha", "beta"]);
console.log(`exit ${run.exitCode}`);
console.log(run.output.trim());
