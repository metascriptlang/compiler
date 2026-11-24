// A `move a` into a constructor argument or a plain function argument consumes `a`, so a later read of it is refused
// instead of reading a copy that a second destroy hook then frees.
// GUARD-CHECK-FAIL cannot move 'a': variable is still used after this point
// GUARD-CHECK-FAIL cannot move 'l': variable is still used after this point

struct S { id: int32; name: string; }
function onDestroy(this x: S): void { console.log("destroy " + String(x.id)); }
function mk(i: int32): S { return { id: i, name: "n" + String(i) }; }
class Box { s: S; constructor(s: S) { this.s = s; } }
function take(s: S): int32 { return s.id; }

class Leaf { id: int32 = 3; }
class Holder { l: Leaf; constructor(l: Leaf) { this.l = l; } }
function takeLeaf(l: Leaf): int32 { return l.id; }

function intoConstructor(): void {
	const a = mk(1);
	const b = new Box(move a); // GUARD-REFUSED
	console.log("b " + String(b.s.id) + " a " + String(a.id));
}

function intoFunction(): void {
	const a = mk(2);
	const n = take(move a); // GUARD-REFUSED
	console.log("n " + String(n) + " a " + String(a.id));
}

function classIntoConstructor(): int32 {
	const l = new Leaf();
	const h = new Holder(move l); // GUARD-REFUSED
	return h.l.id + l.id;
}

function classIntoFunction(): int32 {
	const l = new Leaf();
	const n = takeLeaf(move l); // GUARD-REFUSED
	return n + l.id;
}
