// @stdout: call 2 -1 | local 2 -1 | field 2 -1 | array 2 -1 | member 2 -1 | wide 3 | once 2 -1 calls=2

function size(view: Readonly<Span<uint8>> | null): int32 {
	return view === null ? -1 : view.length as int32;
}

function viaCall(a: Vec<uint8> | null): int32 {
	return size(a);
}

function viaLocal(a: Vec<uint8> | null): int32 {
	let view: Readonly<Span<uint8>> | null = null;
	view = a;
	const again: Readonly<Span<uint8>> | null = a;
	if (view === null || again === null) return -1;
	return view.length == again.length ? view.length as int32 : -2;
}

struct Touch {
	before: Readonly<Span<uint8>> | null;
}

function touchSize(t: Touch): int32 {
	return t.before === null ? -1 : t.before.length as int32;
}

function viaField(a: Vec<uint8> | null): int32 {
	return touchSize({ before: a });
}

function viaArray(a: uint8[] | null): int32 {
	return size(a);
}

struct Change {
	before: Vec<uint8> | null;
	after: Vec<uint8> | null;
}

function viaMember(c: Change): string {
	return `${size(c.before)} ${size(c.after)}`;
}

function wideSize(view: Readonly<Span<int64>> | null): int32 {
	return view === null ? -1 : view.length as int32;
}

function viaWide(a: Vec<int64> | null): int32 {
	return wideSize(a);
}

let calls = 0;
function make(n: int32): Vec<uint8> | null {
	calls += 1;
	if (n == 0) return null;
	let v: Vec<uint8> = [];
	for (let i = 0; i < n; i += 1) v.push(i as uint8);
	return v;
}

const parts: string[] = [];
parts.push(`call ${viaCall([1, 2])} ${viaCall(null)}`);
parts.push(`local ${viaLocal([1, 2])} ${viaLocal(null)}`);
parts.push(`field ${viaField([1, 2])} ${viaField(null)}`);
parts.push(`array ${viaArray([1, 2])} ${viaArray(null)}`);
parts.push(`member ${viaMember({ before: [1, 2], after: null })}`);
parts.push(`wide ${viaWide([1, 2, 3])}`);
const made = size(make(2));
const absent = size(make(0));
parts.push(`once ${made} ${absent} calls=${calls}`);
console.log(parts.join(" | "));
