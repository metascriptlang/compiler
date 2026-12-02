// The image open, symbol and failure calls of the hot-reload engine are std/hcr/image.cms, and
// runtime/hcr.h defines none of them, so a reader of the dynamic-library wrappers cannot come back:
// no source, header, script or doc of the tree (outside out/ and zprobe/) names one.
//
// RED PRE-FIX: examples/hcrProbe still read msHcrImageOpen and the rest. GREEN POST-FIX: GUARD-OK.

import { readFile, readDir, isDir } from "std/fs";
import { cwd, exit } from "std/process";

const root = cwd();
let failed = 0;

function text(path: string): string {
	const read = readFile(`${root}/${path}`);
	if (read.ok) return read.value;
	console.log(`GUARD-FAIL cannot read ${path}`);
	exit(1);
	return "";
}

const image = text("std/hcr/image.cms");
const wrappers = ["msHcrImageOpen", "msHcrImageSymbol", "msHcrImageFailure", "msHcrImageClose", "msHcrImageAddress", "msHcrImageLastError", "msHcrImageNull", "msHcrImageIsNull", "msHcrImageCallInit", "msHcrImageCallProbe", "MS_HCR_IMAGE_EXT"];
const skipDirs = ["out", "zprobe", "paper", ".git", "vendor", "node_modules"];
const readable = [".ms", ".cms", ".c", ".h", ".md", ".sh", ".ts", ".js", ".json"];
const self = "src/test/guard/hcrImageIsStd.ms";

function scan(path: string): void {
	for (const entry of readDir(`${root}/${path}`)) {
		const name = entry.endsWith("/") ? entry.slice(0, entry.length - 1) : entry;
		const at = path == "" ? name : `${path}/${name}`;
		if (isDir(`${root}/${at}`)) {
			if (!skipDirs.includes(name)) scan(at);
			continue;
		}
		if (at == self || !readable.some((ext) => name.endsWith(ext))) continue;
		const body = text(at);
		for (const name of wrappers) {
			if (body.includes(name)) {
				console.log(`GUARD-FAIL ${at} still names ${name}`);
				failed += 1;
			}
		}
	}
}

scan("");
for (const name of ["imageOpen", "imageSymbol", "imageFailure"]) {
	if (!image.includes(`export function ${name}(`)) {
		console.log(`GUARD-FAIL std/hcr/image.cms does not export ${name}`);
		failed += 1;
	}
}
if (failed > 0) exit(1);
console.log("GUARD-OK");
