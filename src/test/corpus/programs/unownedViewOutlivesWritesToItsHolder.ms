// @stdout: holder mutated n1
// @stdout: edge overwritten n2
// @stdout: pushed and cleared n3
// @stdout: holder ended n4
// @stdout: global holder replaced n5
// @stdout: owner released n6
// @stdout: holder's own field cut n7
// note: a value read through an Unowned<T> edge into a local stays readable whatever writes or ends the holder it was read from, because the holder never owns the target; it stays readable too when the target's last owner or a field of the holder itself is released while the local is in use.
class N {
	name: string;
	next: N | null = null;
	at: Unowned<N> | null = null;
	constructor(name: string) { this.name = name; }
}
class H {
	id: int32 = 0;
	at: Unowned<N> | null = null;
}

function bump(h: H): int32 {
	h.id += 1;
	return h.id;
}

function cut(n: N): int32 {
	n.next = null;
	return 0;
}

function holderMutated(h: H): string {
	const k = h.at;
	bump(h);
	return k != null ? k.name : "none";
}

function edgeOverwritten(h: H, other: N): string {
	const k = h.at;
	h.at = other;
	return k != null ? k.name : "none";
}

function pushedAndCleared(flat: readonly Unowned<N>[]): string {
	const seen: Unowned<N>[] = [];
	let last = "none";
	for (const k of flat) {
		seen.push(k);
		seen.length = 0;
		last = k.name;
	}
	return last;
}

function holderEnded(target: N): string {
	let k: N | null = null;
	{
		const h = new H();
		h.at = target;
		k = h.at;
	}
	return k != null ? k.name : "none";
}

let globalHolder = new H();
function globalHolderReplaced(): string {
	const k = globalHolder.at;
	globalHolder = new H();
	return k != null ? k.name : "none";
}

class Keep { items: N[] = []; }
function ownerReleased(h: H, keep: Keep): string {
	const k = h.at;
	keep.items = [];
	return k != null ? k.name : "none";
}

function holdersOwnFieldCut(h: N): string {
	const v = h.next;
	const k = h.at;
	if (v == null || k == null) return "none";
	cut(k);
	return v.name;
}

const n1 = new N("n1");
const n2 = new N("n2");
const h1 = new H();
h1.at = n1;
console.log("holder mutated", holderMutated(h1));
const h2 = new H();
h2.at = n2;
console.log("edge overwritten", edgeOverwritten(h2, n1));
const n3 = new N("n3");
const flat: Unowned<N>[] = [n3];
console.log("pushed and cleared", pushedAndCleared(flat));
const n4 = new N("n4");
console.log("holder ended", holderEnded(n4));
const n5 = new N("n5");
globalHolder.at = n5;
console.log("global holder replaced", globalHolderReplaced());
const keep = new Keep();
keep.items.push(new N("n" + (6).toString()));
const h6 = new H();
h6.at = keep.items[0];
console.log("owner released", ownerReleased(h6, keep));
const n7 = new N("self");
n7.next = new N("n" + (7).toString());
n7.at = n7;
console.log("holder's own field cut", holdersOwnFieldCut(n7));
