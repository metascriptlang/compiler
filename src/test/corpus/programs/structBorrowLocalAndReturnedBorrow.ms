// @stdout: local 4 5 | returned 4 | chain 14 | read-after 4 5 | pick 9
// note: a Borrow of a scalar struct is the address of its place on the Raiser: a Borrow bound to a local reads the owner after the owner changes, and a Borrow returned from a function points at the caller's struct, which outlives the callee's frame

struct Pt { x: int32; y: int32; }

function self(p: Pt): Borrow<Pt> { return p; }
function head(a: Pt, b: Pt): Borrow<Pt> { return a; }
function chain(p: Pt): int32 {
	const b = self(p);
	const c = self(b);
	return b.x + c.y + 5;
}

function main(): void {
	let owner: Pt = { x: 4, y: 5 };
	const b: Borrow<Pt> = owner;
	const local = `local ${b.x} ${b.y}`;
	const r = self(owner);
	const returned = `returned ${r.x}`;
	const ch = `chain ${chain(owner)}`;
	const left: Pt = { x: 1, y: 2 };
	const right: Pt = { x: 9, y: 3 };
	const pick = `pick ${head(right, left).x}`;
	console.log(local, "|", returned, "|", ch, "|", `read-after ${owner.x} ${owner.y}`, "|", pick);
}
main();
