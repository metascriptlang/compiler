// @stdout: 111 inner-fin;inner-fin;outer-fin;array-fin;
let trace: string = "";

function note(s: string): void {
	trace = trace + s + ";";
}

function* inner(): Iterator<int32> {
	try {
		yield 1;
		yield 2;
		yield 3;
	} finally {
		note("inner-fin");
	}
}

function* viaDelegate(): Iterator<int32> {
	yield* inner();
}

function* guarded(): Iterator<int32> {
	try {
		yield* inner();
	} finally {
		note("outer-fin");
	}
}

function* guardedArray(): Iterator<int32> {
	try {
		yield* [1, 2, 3];
	} finally {
		note("array-fin");
	}
}

function firstOnly(it: Iterator<int32>): int32 {
	let first: int32 = 0;
	for (const v of it) {
		first = v;
		break;
	}
	return first;
}

const a = firstOnly(viaDelegate());
const b = firstOnly(guarded());
const c = firstOnly(guardedArray());
console.log(String(a) + String(b) + String(c) + " " + trace);
