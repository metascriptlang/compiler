class Box {
	n: int32;
	constructor(n: int32) {
		this.n = n;
	}
}

test "iterator reduce: without an initial value over a nullable string element" {
	const ns: (string | null)[] = [null, "x", null];
	assert (ns.values().reduce((a, b) => (a ?? "n") + (b ?? "n")) ?? "z") == "nxn";
}

test "iterator for-of: a nullable class element keeps its null and its value" {
	const boxes: (Box | null)[] = [new Box(4), null, new Box(9)];
	let seen = "";
	for (const b of boxes.values()) seen += b == null ? "-" : `${b.n}`;
	assert seen == "4-9";
}

test "iterator next: a manual loop reads a nullable element through the result" {
	const ns: (string | null)[] = ["a", null, "c"];
	const it = ns.values();
	let seen = "";
	while (true) {
		const r = it.next();
		if (r.done) break;
		seen += r.value ?? "_";
	}
	assert seen == "a_c";
}
