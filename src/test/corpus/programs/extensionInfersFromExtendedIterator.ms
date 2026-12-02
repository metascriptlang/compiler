// @stdout: 1|2|s|9|7|a
// note: a generic extension on `Iterator<T>` binds T from a value whose struct extends it, through one or two levels of `extends`, for a generic or a plain struct, and the receiver reaches the extension as the base.
struct Tagged<T> extends Iterator<T> {
	tag: string;
}

struct Tagged2<T> extends Tagged<T> {
	extra: int32;
}

struct Plain extends Iterator<int32> {
	tag: string;
}

class Box<T> {
	v: T;
	constructor(v: T) { this.v = v; }
}

class Crate<T> extends Box<T> {}

function first<T>(this it: Iterator<T>): T | null {
	const r = it.next();
	return r.done ? null : r.value;
}

function unbox<T>(this b: Box<T>): T {
	return b.v;
}

let k: int32 = 0;
const t: Tagged<int32> = {
	next: () => {
		k += 1;
		return { done: false, value: k };
	},
	tag: "t",
};
const deep: Tagged2<string> = {
	next: () => ({ done: false, value: "s" }),
	tag: "d",
	extra: 1,
};
const plain: Plain = { next: () => ({ done: false, value: 9 }), tag: "p" };
const crate = new Crate<int32>(7);
const word = new Crate<string>("a");

console.log(`${t.first()}|${t.first()}|${deep.first()}|${plain.first()}|${crate.unbox()}|${word.unbox()}`);
