// note: arguments after selfCommand reach the re-run program one by one, a space, a quote or an empty string included, because the command is a file and its leading arguments rather than a shell line.
// @stdout: 4 [a b] [it's] [say "hi"] []
import { argv, selfCommand, execFileCapture, exit } from "std/process";

if (argv.length > 1 && argv[1] == "child") {
	const rest = argv.slice(2);
	console.log(`${rest.length} ${rest.map((a) => `[${a}]`).join(" ")}`);
	exit(0);
}

const self = selfCommand();
const run = execFileCapture(self[0], [...self.slice(1), "child", "a b", "it's", `say "hi"`, ""]);
console.log(run.ok ? run.value.trim() : `failed ${run.error.message}`);
