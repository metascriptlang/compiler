// @stdout: asyncJoin Changed:false,Focused:false,Empty:true
// @stdout: asyncSubUnion Changed,Focused,Empty
// @stdout: closureSubUnion Focused/Focused
// @stdout: literalJoin square,dot,r3,circle
enum Kind {
	Closed,
	Changed,
	Focused,
	Empty,
}

struct Event = match (kind: Kind) {
	Kind.Closed => { pane: int32 },
	Kind.Changed => { count: int32 },
	Kind.Focused => { pane: int32 },
	Kind.Empty => {},
};

type Shape = { tag: "circle", r: int32 } | { tag: "square", side: int32 } | { tag: "dot" };

function events(): Event[] {
	return [{ kind: Kind.Changed, count: 1 }, { kind: Kind.Focused, pane: 7 }, { kind: Kind.Empty }];
}

function shapes(): Shape[] {
	return [{ tag: "square", side: 2 }, { tag: "dot" }, { tag: "circle", r: 3 }];
}

async function asyncJoin(): Promise<string> {
	const seen: string[] = [];
	let forgotten = 0;
	for (const e of events()) {
		if (e.kind == Kind.Closed) { forgotten += e.pane; }
		await sleepAsync(1);
		seen.push(`${Kind[e.kind]}:${e.kind == Kind.Empty}`);
	}
	return seen.join(",");
}

async function asyncSubUnion(): Promise<string> {
	const seen: string[] = [];
	for (const e of events()) {
		if (e.kind != Kind.Closed) {
			await sleepAsync(1);
			seen.push(Kind[e.kind]);
		}
	}
	return seen.join(",");
}

function closureSubUnion(): string {
	const e: Event = { kind: Kind.Focused, pane: 7 };
	const later = (): string => Kind[e.kind];
	if (e.kind != Kind.Closed) return `${Kind[e.kind]}/${later()}`;
	return "closed";
}

async function literalJoin(): Promise<string> {
	const seen: string[] = [];
	for (const s of shapes()) {
		if (s.tag == "circle") { seen.push(`r${s.r}`); }
		await sleepAsync(1);
		seen.push(s.tag);
	}
	return seen.join(",");
}

console.log("asyncJoin", await asyncJoin());
console.log("asyncSubUnion", await asyncSubUnion());
console.log("closureSubUnion", closureSubUnion());
console.log("literalJoin", await literalJoin());
