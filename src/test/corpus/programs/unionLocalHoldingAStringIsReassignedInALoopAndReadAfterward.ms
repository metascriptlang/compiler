// @stdout: 3 45 7 11
// note: a fresh string assigned to a union local inside a loop outlives the next iteration's read of the old one: two loop lengths, a struct-or-string union whose arms alternate, and a nested loop over a nullable union.

function f(n: int32): int32 {
	let v: int32 | string = n;
	let s: int32 = 0;
	for (let i: int32 = 0; i < 3; i++) {
		s += typeof v === "string" ? v.length : 0;
		v = "x" + "y".repeat(i);
	}
	return s;
}
function g(n: int32): int32 {
	let v: int32 | string = n;
	let s: int32 = 0;
	for (let i: int32 = 0; i < 10; i++) {
		s += typeof v === "string" ? v.length : 0;
		v = "x" + "y".repeat(i);
	}
	return s;
}
struct P { a: int32; t: string; }
function h(n: int32): int32 {
	let v: P | string = "s";
	let s: int32 = 0;
	for (let i: int32 = 0; i < 4; i++) {
		s += typeof v === "string" ? v.length : v.t.length;
		v = i % 2 == 0 ? { a: i, t: "q" + "r".repeat(i) } : "x" + "y".repeat(i);
	}
	return s;
}
function nested(n: int32): int32 {
	let v: int32 | string | null = n;
	let s: int32 = 0;
	for (let i: int32 = 0; i < 3; i++) {
		for (let j: int32 = 0; j < 2; j++) {
			if (typeof v === "string") s += v.length;
			v = "x" + "y".repeat(i + j);
		}
	}
	return s;
}
console.log(f(2), g(2), h(1), nested(1));
