// @stdout: circle 3 5
// @stdout: c:circle 2
// @stdout: a 7
// @stdout: 3
// @stdout: ro 1
// note: `e satisfies T` keeps the type and the value of `e` and binds with the relational operators, looser than `+` and `-`, so `10 - 4 satisfies number - 3` is `(10 - 4) - 3`; that line alone is accepted by tsc 5.9.2 and prints node's 3, the rest of the program uses `int32` and a null guard on a satisfies operand, which TypeScript does not take.
interface Shape { kind: string; size: number }
type Kind = "circle" | "square";
function onlyCircle(k: "circle"): string { return "c:" + k; }
function twice(f: (n: int32) => int32, n: int32): int32 { return f(f(n)); }

const k = "circle" satisfies Kind;
const n = 3 satisfies number;
const inc = ((x) => x + 1) satisfies (n: int32) => int32;
console.log(k, n, twice(inc, 3));

const s = { kind: "circle", size: 2 } satisfies Shape;
console.log(onlyCircle(k), s.size);

function label(x: string | null): string {
	if ((x satisfies string | null) != null) return x;
	return "none";
}
const shape: Shape = { kind: "a", size: 7 };
const same = shape satisfies Shape;
console.log(label("a"), same.size);

const total = 10 - 4 satisfies number - 3;
console.log(total);

const view: Readonly<Shape> = { kind: "ro", size: 1 };
const seen = view satisfies Shape;
console.log(seen.kind, seen.size);
