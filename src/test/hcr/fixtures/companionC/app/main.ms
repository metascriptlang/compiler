import { readFile, writeFile } from "std/fs";
import { exit } from "std/process";
import { reload, lastReload, reloadKindName, ReloadKind } from "std/hcr";
import { drained, bumpFromDrain } from "./drain";
import { level, bumpFromPump } from "./pump";

reload();
console.log(`HCR-COMPANION start ${drained()} ${level()} ${bumpFromDrain()} ${bumpFromPump()}`);
const edit = readFile("../drainEdit.ms");
if (!edit.ok || !writeFile("drain.ms", edit.value).ok) {
	console.log("HCR-COMPANION cannot write drain.ms");
	exit(1);
}
const deadline = performance.now() + 120000;
let done = false;
while (!done && performance.now() < deadline) {
	const kind = reload();
	if (kind == ReloadKind.Reloaded) {
		console.log(`HCR-COMPANION reloaded ${lastReload().modules.join(",")} ${drained()} ${bumpFromDrain()}`);
		done = true;
	} else if (kind != ReloadKind.NoChange && kind != ReloadKind.Pending) {
		console.log(`HCR-COMPANION ${reloadKindName(kind)} ${lastReload().reason}`);
		done = true;
	} else {
		await sleepAsync(20);
	}
}
if (!done) console.log("HCR-COMPANION timed out");
