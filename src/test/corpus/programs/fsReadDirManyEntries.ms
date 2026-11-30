// @stdout: Many entries: 3 checks OK
// @skip-js: native directory enumeration
// @skip-raiser: native directory enumeration

import { basename, join, readDirNames, readDir, mkdir, remove, rmdir, writeFile } from "std/fs";
import { argv } from "std/process";

const COUNT = 5000;

function check(ok: boolean, what: string): void {
	if (!ok) throw new Error("check failed: " + what);
}

const root = argv.length > 1 ? argv[1] : "out/fsReadDirManyEntries-" + basename(argv[0]);
const made = mkdir(root);
check(made.ok, "root made");
const longName = "n".repeat(200);
for (let i = 0; i < COUNT; i += 1) {
	check(writeFile(join(root, longName + i.toString()), "").ok, "file " + i);
}
check(mkdir(join(root, "sub")).ok, "sub made");
const entries = readDir(root);
check(entries.length == COUNT + 1, "readDir counts every entry");
check(entries.filter((e) => e == "sub/").length == 1, "a directory carries its slash");
const names = readDirNames(root);
check(names.ok && names.value.length == COUNT + 1, "readDirNames counts every entry");
for (const n of names.ok ? names.value : []) {
	if (n == "sub") rmdir(join(root, n)); else remove(join(root, n));
}
rmdir(root);
console.log("Many entries: 3 checks OK");
