import { argv } from "std/process";
import { ensureDir, readFile, writeFile } from "std/fs";

writeFile("../repo.args", argv.slice(1).join("\n") + "\n");
const rcFile = readFile("../fakeBuilder.rc");
const mainRc = (rcFile.ok ? rcFile.value : "0").trim();
ensureDir("out/reruns");
ensureDir("out/gate-main/out/reruns");
writeFile("out/reruns/main.log", "\nSECS=1\nRC=" + mainRc + "\nEND\n");
for (let run = 1; run <= 3; run++) {
	const c = "FAIL hookOrder: the ledger differs\n\nSECS=1\nRC=1\nEND\n";
	writeFile("out/reruns/guard." + run + ".log", c);
	writeFile("out/gate-main/out/reruns/guard." + run + ".log", c);
}
