// @stdout: 2 2 2 2|3 3 3 3
// note: a `this ref arr: Vec<T>` receiver resizes the caller's container whichever shape holds it: a Vec local, a T[] local, a T[] class field, a Vec struct field. Before, C passed the address of the T[] slot for the two T[] shapes (exit 139 or a garbage length).
class Holder { items: int32[] = [1]; }
struct Bag { v: Vec<int32>; }
function grow(this ref arr: Vec<int32>, x: int32): void { arr.push(x); }
function growAny<T>(this ref arr: Vec<T>, x: T): void { arr.push(x); }

function main(): void {
	let v: Vec<int32> = [1];
	const a: int32[] = [1];
	const h = new Holder();
	let bag: Bag = { v: [1] };
	v.grow(2);
	a.grow(2);
	h.items.grow(2);
	bag.v.grow(2);
	const first = `${v.length} ${a.length} ${h.items.length} ${bag.v.length}`;
	v.growAny(3);
	a.growAny(3);
	h.items.growAny(3);
	bag.v.growAny(3);
	console.log(`${first}|${v.length} ${a.length} ${h.items.length} ${bag.v.length}`);
}
main();
