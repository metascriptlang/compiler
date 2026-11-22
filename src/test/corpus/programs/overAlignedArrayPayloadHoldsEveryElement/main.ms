// An array payload of elements a header aligns to 64 holds all of them: its block is as large as its
// elements start offset (64) plus their sizes, so filling many neighbouring arrays leaves each one intact.
//
// @skip-js: a C header import binds C symbols; the JS backend has no C linkage
// @skip-raiser: the Raiser VM has no host bridge for the header's inline functions
// @stdout: arrays=64 wrong=0
// @exit: 0

@include("./overAligned.h");
import { OverAligned64 } from "./overAligned.h";

function main(): void {
	const arrays: OverAligned64[][] = [];
	for (let i = 0; i < 64; i++) {
		const a: OverAligned64[] = [{ a: i }, { a: i + 1000 }, { a: i + 2000 }, { a: i + 3000 }];
		arrays.push(a);
	}
	let wrong = 0;
	for (let i = 0; i < arrays.length; i++) {
		const a = arrays[i];
		if (a[0].a != i || a[1].a != i + 1000 || a[2].a != i + 2000 || a[3].a != i + 3000) wrong++;
	}
	console.log(`arrays=${arrays.length} wrong=${wrong}`);
}
main();
