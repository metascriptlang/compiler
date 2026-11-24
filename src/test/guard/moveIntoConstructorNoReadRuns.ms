// The accepted neighbour of moveIntoConstructorThenReadRefuses: a `move a` into a constructor or a function argument
// with no later read of `a` runs, and the destroy hook sees each moved value once; the emptied source's zero value
// is a different id and is not counted.

struct S { id: int32; name: string; }
let destroyedOne = 0;
let destroyedTwo = 0;
function onDestroy(this x: S): void {
	if (x.id == 1) destroyedOne += 1;
	if (x.id == 2) destroyedTwo += 1;
}
function mk(i: int32): S { return { id: i, name: "n" + String(i) }; }
class Box { s: S; constructor(s: S) { this.s = s; } }
function take(s: S): int32 { return s.id; }

function intoConstructor(): int32 {
	const a = mk(1);
	const b = new Box(move a);
	return b.s.id;
}

function intoFunction(): int32 {
	const a = mk(2);
	return take(move a);
}

function main(): int32 {
	if (intoConstructor() != 1) { throw "GUARD RED: constructor argument value"; }
	if (destroyedOne != 1) { throw "GUARD RED: constructor argument destroyed " + String(destroyedOne) + " times"; }
	if (intoFunction() != 2) { throw "GUARD RED: function argument value"; }
	if (destroyedTwo != 1) { throw "GUARD RED: function argument destroyed " + String(destroyedTwo) + " times"; }
	console.log("GUARD-OK");
	return 0;
}
main();
