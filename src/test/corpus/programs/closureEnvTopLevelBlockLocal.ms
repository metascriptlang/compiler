// @stdout: skip | arm 8 | nested 5 | shared 2 | switch 11 | loop 20 | loop 21 | while 30 | while 31
// A closure over a top-level block local sees one shared binding, whichever arm first captured it.
const lines: string[] = [];
let gate: int32 = 3;

if (gate < 100) {
	let a: int32 = 8;
	if (a != 3) {
		lines.push("skip");
	} else {
		const never = (): int32 => a;
		lines.push("never " + String(never()));
	}
	const later = (): int32 => a;
	lines.push("arm " + String(later()));
}

if (gate < 100) {
	if (gate > 1) {
		let b: int32 = 5;
		if (b == 0) {
			const never = (): int32 => b;
			lines.push("never " + String(never()));
		}
		const later = (): int32 => b;
		lines.push("nested " + String(later()));
	}
}

{
	let c: int32 = 0;
	const read = (): int32 => c;
	const bump = (): void => { c = c + 1; };
	bump();
	bump();
	lines.push("shared " + String(read()));
}

switch (gate) {
	case 3: {
		let d: int32 = 11;
		if (d == 0) {
			const never = (): int32 => d;
			lines.push("never " + String(never()));
		}
		const later = (): int32 => d;
		lines.push("switch " + String(later()));
	}
}

for (let i: int32 = 0; i < 2; i += 1) {
	let e: int32 = 20 + i;
	if (e == 0) {
		const never = (): int32 => e;
		lines.push("never " + String(never()));
	}
	const later = (): int32 => e;
	lines.push("loop " + String(later()));
}

let n: int32 = 0;
while (n < 2) {
	let f: int32 = 30 + n;
	if (f == 0) {
		const never = (): int32 => f;
		lines.push("never " + String(never()));
	}
	const later = (): int32 => f;
	lines.push("while " + String(later()));
	n += 1;
}

console.log(lines.join(" | "));
