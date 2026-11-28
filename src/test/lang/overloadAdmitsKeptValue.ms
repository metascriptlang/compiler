// An overloaded plain function (not an extension) admits a `satisfies` value, its copy and a named value as a single function does.

interface Disc { kind: "round" | "oval"; r: number }
interface DiscBase { kind: "round" | "oval" }
function weigh(s: Readonly<Disc>): string { return "disc" + s.r; }
function weigh(s: string): string { return "text" + s; }
function sized(s: Readonly<Disc>): string;
function sized(s: Readonly<DiscBase>): string;
function sized(s: Readonly<Disc> | Readonly<DiscBase>): string { return "kind:" + s.kind; }

test "an overloaded function takes a satisfies value, its copy and a named value as a single function does" {
	const kept = { kind: "round", r: 2 } satisfies Disc;
	const copy = kept;
	const named: Disc = { kind: "oval", r: 3 };
	assert weigh(kept) == "disc2";
	assert weigh(copy) == "disc2";
	assert weigh(named) == "disc3";
	assert weigh("x") == "textx";
}

test "an overload set of signatures takes a satisfies value that two of them admit" {
	const kept = { kind: "round", r: 2 } satisfies Disc;
	const named: Disc = { kind: "oval", r: 3 };
	assert sized(kept) == "kind:round";
	assert sized(named) == "kind:oval";
}
