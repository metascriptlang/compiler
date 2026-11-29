// Parity program — a union of number literals of one base or of string literals is held as its base type, as C holds it
// (`literalUnionBase`); enum-member and boolean literal unions, which C tags, ride along as their neighbours:
// in a local, a parameter and a result, a class and a struct field, an array element and a closure capture,
// read back through a switch, an equality and a template. Casts, typeof, arithmetic over a for-of element, enum reverse index
// and a Map value of such a union are left out: inbox 2026-11-29-a-number-literal-union-value-breaks-in-casts-arithmetic-reverse-index-and-nullish-results.
// @stdout: step 2 5 7 last=2 half=0.5
// @stdout: color g b
// @stdout: flag true false eq=true
// @stdout: mode b,a,b
// @stdout: field 7 1.5 b true struct=5
// @stdout: closure 6
// @exit: 0

enum Color { Red, Green, Blue }

type Step = 2 | 5 | 7;
type Half = 0.5 | 1.5;
type Warm = Color.Green | Color.Blue;
type Flag = true | false;
type Mode = "a" | "b";

class Holder {
	step: Step = 7;
	half: Half = 1.5;
	color: Warm = Color.Blue;
	flag: Flag = true;
}

struct Pair {
	step: Step;
	mode: Mode;
}

function next(s: Step): Step {
	return s == 2 ? 5 : s == 5 ? 7 : 2;
}

function letter(c: Warm): string {
	switch (c) {
		case Color.Green: return "g";
		case Color.Blue: return "b";
	}
}

function flip(f: Flag): Flag {
	return !f;
}

function main(): void {
	let s: Step = 2;
	const seen: Step[] = [];
	for (let i = 0; i < 3; i += 1) {
		seen.push(s);
		s = next(s);
	}
	const half: Half = s == 2 ? 0.5 : 1.5;
	console.log(`step ${seen[0]} ${seen[1]} ${seen[2]} last=${s} half=${half}`);
	const warm: Warm[] = [Color.Green, Color.Blue];
	console.log(`color ${letter(warm[0])} ${letter(warm[1])}`);
	const f: Flag = true;
	console.log(`flag ${f} ${flip(f)} eq=${flip(flip(f)) == f}`);
	const modes: Mode[] = ["b", "a", "b"];
	console.log(`mode ${modes.join(",")}`);
	const h = new Holder();
	const p: Pair = { step: 5, mode: "a" };
	console.log(`field ${h.step} ${h.half} ${letter(h.color)} ${h.flag} struct=${p.step}`);
	let captured: Step = 5;
	const bump = (): number => captured + 1;
	console.log(`closure ${bump()}`);
}
main();
