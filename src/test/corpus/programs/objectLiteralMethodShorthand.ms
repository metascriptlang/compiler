// Method shorthand in an object literal is the property whose value is a function expression:
// `name(params): T { body }` is `name: function (params): T { body }`.
// @stdout: typed=7 inferred=4 params=11 plain=x nested=9 passed=6 twice=27 iface=press=1/#7 asyncTwo=2

interface Props {
	onPress(): void;
	label?(n: int32): string;
}

const typed = { f(): int32 { return 7; } };
const inferred = { g() { return 4; } };
const withParams = { add(a: int32, b: int32): int32 { return a + b; } };
let said = "";
const plain = { say(): void { said = "x"; } };
const nested = { inner: { deep(n: int32): int32 { return n * 3; } } };

interface Runner { run(n: int32): int32; }
function apply(h: Runner, n: int32): int32 { return h.run(n); }
function twice(f: (n: int32) => int32, n: int32): int32 { return f(f(n)); }

let pressed = 0;
const props: Props = {
	onPress(): void { pressed = pressed + 1; },
	label(n: int32): string { return `#${n}`; },
};

const asyncOnly = { async two(): Promise<int32> { return 2; } };

plain.say();
props.onPress();
const lab = props.label;

async function main(): Promise<void> {
	const two = await asyncOnly.two();
	console.log(`typed=${typed.f()} inferred=${inferred.g()} params=${withParams.add(4, 7)} plain=${said} nested=${nested.inner.deep(3)} passed=${apply({ run(n: int32): int32 { return n + 3; } }, 3)} twice=${twice(nested.inner.deep, 3)} iface=press=${pressed}/${lab ? lab(7) : "none"} asyncTwo=${two}`);
}
main();
