// The image open, symbol and failure calls of the hot-reload engine are std/hcr/image.cms, and
// runtime/hcr.h defines none of them, so a reader of the dynamic-library wrappers cannot come back.
//
// RED PRE-FIX: runtime/hcr.h defined msHcrImageOpen and the rest. GREEN POST-FIX: GUARD-OK.

import { readFile } from "std/fs";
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

const header = text("runtime/hcr.h");
const image = text("std/hcr/image.cms");

for (const name of ["msHcrImageOpen", "msHcrImageSymbol", "msHcrImageFailure", "msHcrImageNull", "msHcrImageIsNull", "msHcrImageCallInit", "msHcrImageCallProbe", "MS_HCR_IMAGE_EXT"]) {
	if (header.includes(name)) {
		console.log(`GUARD-FAIL runtime/hcr.h still defines ${name}`);
		failed += 1;
	}
}
for (const name of ["imageOpen", "imageSymbol", "imageFailure"]) {
	if (!image.includes(`export function ${name}(`)) {
		console.log(`GUARD-FAIL std/hcr/image.cms does not export ${name}`);
		failed += 1;
	}
}
if (failed > 0) exit(1);
console.log("GUARD-OK");
