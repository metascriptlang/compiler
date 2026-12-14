// @stdout: 1 2|s1 s2|7 8
// note: a hand-written `next` whose return type is written `IteratorResult<T>` is the `next` an `Iterator<T>` asks for, as an arrow, as a named function and through a generic return type.
function drain<T>(it: Iterator<T>): string {
	const out: string[] = [];
	for (const x of it) out.push(`${x}`);
	return out.join(" ");
}

function step<T>(it: Iterator<T>): IteratorResult<T> {
	return it.next();
}

let k: int32 = 0;
const arrow: Iterator<int32> = {
	next: (): IteratorResult<int32> => {
		k += 1;
		return k > 2 ? { done: true, value: 0 } : { done: false, value: k };
	},
};

let j: int32 = 0;
function next(): IteratorResult<string> {
	j += 1;
	return j > 2 ? { done: true, value: "" } : { done: false, value: "s" + j };
}
const named: Iterator<string> = { next };

let m: int32 = 6;
const viaStep: Iterator<int32> = {
	next: () => { m += 1; return m > 8 ? { done: true, value: 0 } : { done: false, value: m }; },
};
const a = step<int32>(viaStep).value;
const b = step<int32>(viaStep).value;

console.log(`${drain(arrow)}|${drain(named)}|${a} ${b}`);
