// @stdout: v5n
// @stdout: s7fe3
// @stdout: s7
// @stdout: s7fe3
// @stdout: s7fe3
// note: an array whose element is an instance of a discriminated generic alias owns its elements by the instance's own hooks: a global array pushed with the same alias or with a call converted from another alias, a local array of a converted call, a local `Vec`, and a `Vec` of an instance that holds no managed field, each destroyed at deinit or scope exit. C destroyed those arrays as arrays of counted pointers and decremented the tag word of each element.

type ResA<T> = { ok: true, value: T } | { ok: false, error: string };
type ResB<T> = { ok: true, value: T } | { ok: false, error: string };
type Opt<T> = { some: true, v: T } | { some: false };

function showA(r: ResA<int32>): string { return r.ok ? `s${r.value}` : `f${r.error}`; }
function showB(r: ResB<int32>): string { return r.ok ? `s${r.value}` : `f${r.error}`; }
function mk(): ResA<int32> { return { ok: true, value: 7 }; }
function bad(): ResA<int32> { return { ok: false, error: "e" + `${3}` }; }

function convertedLocal(): string {
	const arr: ResB<int32>[] = [];
	arr.push(mk());
	arr.push(bad());
	return showB(arr[0]) + showB(arr[1]);
}

function vecLocal(): string {
	let v: Vec<ResA<int32>> = [];
	v.push(mk());
	v.push(bad());
	return showA(v[0]) + showA(v[1]);
}

function podVec(): string {
	let v: Vec<Opt<int32>> = [];
	v.push({ some: true, v: 5 });
	v.push({ some: false });
	return (v[0].some ? `v${v[0].v}` : "n") + (v[1].some ? `v${v[1].v}` : "n");
}

const ok = mk();
const sameAlias: ResA<int32>[] = [];
sameAlias.push(ok);
sameAlias.push(bad());
const converted: ResB<int32>[] = [];
converted.push(mk());

console.log(podVec());
console.log(showA(sameAlias[0]) + showA(sameAlias[1]));
console.log(showB(converted[0]));
console.log(convertedLocal());
console.log(vecLocal());
