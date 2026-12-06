// note: a shell line built from selfCommand with each word single-quoted starts the same program, so a path or flag with a space survives the shell.
// @skip-windows: the line is a POSIX shell line
// @stdout: child one two words
import { argv, selfCommand, exec, exit } from "std/process";

function quoted(word: string): string {
	return `'${word.replaceAll("'", "'\\''")}'`;
}

if (argv.length > 1 && argv[1] == "child") {
	console.log(`child ${argv.slice(2).join(" ")}`);
	exit(0);
}

const line = [...selfCommand(), "child", "one", "two words"].map(quoted).join(" ");
const run = exec(line);
console.log(run.ok ? run.value.trim() : `failed ${run.error.message}`);
