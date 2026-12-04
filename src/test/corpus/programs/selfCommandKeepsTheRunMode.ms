// note: the child selfCommand starts is built the way its parent was: `msc run --target=raiser --danger` re-runs in danger, and the C and JS backends re-run the same binary or script. Prints one line on every cell; the Raiser cell under --danger is the variant that tells a dropped flag.
// @stdout: child mode matches
import { argv, selfCommand, execFileCapture, exit } from "std/process";

function modeName(): string {
	when (mode == "danger") {
		return "danger";
	} else when (mode == "release") {
		return "release";
	} else {
		return "debug";
	}
}

if (argv.length > 1 && argv[1] == "child") {
	console.log(modeName());
	exit(0);
}

const self = selfCommand();
const run = execFileCapture(self[0], [...self.slice(1), "child"]);
console.log(run.ok && run.value.trim() == modeName() ? "child mode matches" : `child mode ${run.ok ? run.value.trim() : run.error.message} parent ${modeName()}`);
