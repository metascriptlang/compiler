// @stdout: 1
// @stdout: Ada
// @stdout: 7
// @stdout: 2
// @stdout: 9
// @stdout: 5
// @stdout: 6
type Getter<T> = distinct (() => T);
type Fn<T> = distinct ((x: T) => T);
struct Id { index: int32; }
interface Named { name: string; }
struct Box { f: () => int32; }
type Held<T> = distinct Box;
class Holder { gs: Getter<Id>[] = []; }

const getters: Getter<Id>[] = [];
getters.push(((): Id => ({ index: 1 })) as Getter<Id>);
console.log(getters[0]().index.toString());

const named: Getter<Named>[] = [];
named.push(((): Named => ({ name: "Ada" })) as Getter<Named>);
console.log(named[0]().name);

const step: int32 = 3;
const fns: Fn<int32>[] = [];
fns.push(((x: int32): int32 => x + step) as Fn<int32>);
console.log(fns[0](4).toString());

function local(): void {
	const ls: Getter<Id>[] = [];
	ls.push(((): Id => ({ index: 2 })) as Getter<Id>);
	console.log(ls[0]().index.toString());
}
local();

const h = new Holder();
h.gs.push(((): Id => ({ index: 9 })) as Getter<Id>);
console.log(h.gs[0]().index.toString());

const box: Box = { f: (): int32 => 5 };
const held: Held<int32>[] = [];
held.push(box as Held<int32>);
const back: Box = held[0] as Box;
console.log(back.f().toString());

function localHeld(): void {
	const b: Box = { f: (): int32 => 6 };
	const hs: Held<int32>[] = [];
	hs.push(b as Held<int32>);
	const out: Box = hs[0] as Box;
	console.log(out.f().toString());
}
localHeld();
