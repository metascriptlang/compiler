// @stdout: direct 7
// @stdout: null
// @stdout: closure 8
// @stdout: null
// @stdout: deep 9
// @stdout: null
// @stdout: element 10
// @stdout: null
// @stdout: take 11 zeroed
// note: `f(move d.left)` empties the field before the call, so a callee that overwrites the field and allocates enough to reuse a freed cell still reads the value it was handed: through a direct call, a closure, a field two class hops deep and a Vec element, and a plain `take(move d2.left)` leaves its field empty.
class D { left: N | null = null; }
class N { kind: int32 = 0; data: D = new D(); }
class Mid { inner: D = new D(); }
class Top { mid: Mid = new Mid(); }

const root = new N();
const top = new Top();
const slots: (N | null)[] = [null, null];

function fill(): void {
	const filler: N[] = [];
	for (let i = 0; i < 100; i += 1) filler.push(new N());
}

function direct(c: N | null): N | null {
	root.data.left = new N();
	fill();
	console.log("direct", c!.kind);
	return null;
}

function viaDeep(c: N | null): N | null {
	top.mid.inner.left = new N();
	fill();
	console.log("deep", c!.kind);
	return null;
}

function viaElement(c: N | null): N | null {
	slots[1] = new N();
	fill();
	console.log("element", c!.kind);
	return null;
}

const callback: (c: N | null) => N | null = (c: N | null): N | null => {
	root.data.left = new N();
	fill();
	console.log("closure", c!.kind);
	return null;
};

function take(c: N | null): number { return c == null ? -1 : c.kind; }

function run(): void {
	const node = root;
	const d = node.data;
	root.data.left = new N();
	root.data.left!.kind = 7;
	if (d.left != null) d.left = direct(move d.left);
	console.log(root.data.left == null ? "null" : "set");

	root.data.left = new N();
	root.data.left!.kind = 8;
	if (d.left != null) d.left = callback(move d.left);
	console.log(root.data.left == null ? "null" : "set");

	top.mid.inner.left = new N();
	top.mid.inner.left!.kind = 9;
	top.mid.inner.left = viaDeep(move top.mid.inner.left);
	console.log(top.mid.inner.left == null ? "null" : "set");

	slots[1] = new N();
	slots[1]!.kind = 10;
	slots[1] = viaElement(move slots[1]);
	console.log(slots[1] == null ? "null" : "set");

	const d2 = new D();
	d2.left = new N();
	d2.left.kind = 11;
	const seen = take(move d2.left);
	console.log("take", seen, d2.left == null ? "zeroed" : "kept");
}
run();
