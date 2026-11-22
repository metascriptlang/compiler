// A managed allocation places a type held from a C header on that type's own alignment: a class field,
// every payload of an array that grows from empty, a literal array, and a closure environment.
//
// @skip-js: a C header import binds C symbols; the JS backend has no C linkage
// @skip-raiser: the Raiser VM has no host bridge for the header's inline functions
// @stdout: class64=0 class128=0 grow64=0 grow128=0 literal64=0 literal128=0 sized=0 copy=0 closure=0
// @exit: 0

@include("./overAligned.h");
import { OverAligned64, OverAligned128, overAlignedMod64, overAlignedMod128 } from "./overAligned.h";

class Holds64 { pad: int32 = 1; v: OverAligned64 = { a: 1 }; }
class Holds128 { pad: int32 = 1; v: OverAligned128 = { a: 1 }; }

function misaligned64(a: OverAligned64[]): int32 {
	let bad = 0;
	for (let i = 0; i < a.length; i++) {
		if (overAlignedMod64(a[i] as Ptr<OverAligned64>) != 0) bad++;
	}
	return bad;
}

function misaligned128(a: OverAligned128[]): int32 {
	let bad = 0;
	for (let i = 0; i < a.length; i++) {
		if (overAlignedMod128(a[i] as Ptr<OverAligned128>) != 0) bad++;
	}
	return bad;
}

function main(): void {
	let class64 = 0;
	let class128 = 0;
	for (let i = 0; i < 8; i++) {
		const c = new Holds64();
		const d = new Holds128();
		class64 += overAlignedMod64(c.v as Ptr<OverAligned64>);
		class128 += overAlignedMod128(d.v as Ptr<OverAligned128>);
	}

	let grow64 = 0;
	let grow128 = 0;
	for (let n = 1; n <= 24; n++) {
		const a: OverAligned64[] = [];
		const b: OverAligned128[] = [];
		for (let i = 0; i < n; i++) {
			a.push({ a: i });
			b.push({ a: i });
		}
		grow64 += misaligned64(a);
		grow128 += misaligned128(b);
		if (a[n - 1].a != n - 1 || b[n - 1].a != n - 1) throw new Error(`element lost at ${n}`);
	}

	const lit64: OverAligned64[] = [{ a: 1 }, { a: 2 }, { a: 3 }];
	const lit128: OverAligned128[] = [{ a: 1 }, { a: 2 }, { a: 3 }];
	const sized: OverAligned128[] = new Array<OverAligned128>(5);
	const copied: OverAligned128[] = [...lit128, ...sized];

	let held: OverAligned64 = { a: 7 };
	const probe = (): int32 => overAlignedMod64(held as Ptr<OverAligned64>) + held.a - 7;

	console.log(`class64=${class64} class128=${class128} grow64=${grow64} grow128=${grow128} literal64=${misaligned64(lit64)} literal128=${misaligned128(lit128)} sized=${misaligned128(sized)} copy=${misaligned128(copied)} closure=${probe()}`);
}
main();
