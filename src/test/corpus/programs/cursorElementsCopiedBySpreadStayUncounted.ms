// @skip-js: C-only by design: user lifecycle hooks run where the DRC runs; JS has no destructors
// @stdout: cursor-spread readonly=1 plain=1 tail=2 field=1 rest=2 owned=1 ownedRest=2 total=10
let destroyed = 0;
class Cell { n: int32 = 0; }
function onDestroy(this c: Cell): void { destroyed += 1; }
class Walk { seen: Cursor<Cell>[] = []; }

function spreadReadonly(open: Cursor<Readonly<Cell>>[]): int32 {
	const copy: Cursor<Readonly<Cell>>[] = [...open];
	return copy.length as int32;
}
function spreadPlain(open: Cursor<Cell>[]): int32 {
	const copy: Cursor<Cell>[] = [...open];
	return copy.length as int32;
}
function spreadWithTail(open: Cursor<Cell>[], last: Cursor<Cell>): int32 {
	const copy: Cursor<Cell>[] = [...open, last];
	return copy.length as int32;
}
function spreadField(w: Walk): int32 {
	const copy: Cursor<Cell>[] = [...w.seen];
	return copy.length as int32;
}
function restOf(open: Cursor<Cell>[]): int32 {
	const [first, ...rest] = open;
	return rest.length as int32 + first.n;
}
function spreadOwned(kept: Cell[]): int32 {
	const copy: Cell[] = [...kept];
	return copy.length as int32;
}
function restOwned(kept: Cell[]): int32 {
	const [first, ...rest] = kept;
	return rest.length as int32 + first.n;
}

function count(run: () => void): int32 {
	const before = destroyed;
	run();
	return destroyed - before;
}

let out = "cursor-spread";
out += ` readonly=${count((): void => { const c = new Cell(); const open: Cursor<Readonly<Cell>>[] = [c]; spreadReadonly(open); })}`;
out += ` plain=${count((): void => { const c = new Cell(); const open: Cursor<Cell>[] = [c]; spreadPlain(open); })}`;
out += ` tail=${count((): void => { const a = new Cell(); const b = new Cell(); const open: Cursor<Cell>[] = [a]; spreadWithTail(open, b); })}`;
out += ` field=${count((): void => { const c = new Cell(); const w = new Walk(); w.seen.push(c); spreadField(w); })}`;
out += ` rest=${count((): void => { const a = new Cell(); const b = new Cell(); const open: Cursor<Cell>[] = [a, b]; restOf(open); })}`;
out += ` owned=${count((): void => { const kept: Cell[] = [new Cell()]; spreadOwned(kept); })}`;
out += ` ownedRest=${count((): void => { const kept: Cell[] = [new Cell(), new Cell()]; restOwned(kept); })}`;
out += ` total=${destroyed}`;
console.log(out);
