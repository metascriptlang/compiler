// @stdout: raising index: T,caught,
// @stdout: raising index compound: T,caught,
// @stdout: raising value: mk,T,caught,
// @stdout: index: i,v,
// @stdout: index compound: i,v,
// @stdout: member: mk,v,
// @stdout: member compound: mk,v,
// @stdout: nested index: a,b,v,
// @stdout: await index: i,h,
// @stdout: await index compound: i,h,
// @stdout: await member: mk,h,
// @stdout: await nested index: a,b,h,
// note: the calls of an assignment target (an index, an object, a nested index) run before the right side, and a target call that raises leaves the right side unrun; the same holds for a compound assignment, a member target and an await on the right. Each row prints the calls it made in order.

let trace = "";
function t(tag: string, v: int32): int32 {
	trace += `${tag},`;
	return v;
}
function thrower(): int32 {
	trace += "T,";
	throw new Error("bad");
}
class Box { n: int32 = 0; }
const box = new Box();
function mk(): Box {
	trace += "mk,";
	return box;
}
async function later(): Promise<int32> {
	trace += "h,";
	return 2;
}
const cells: int32[] = [0, 0, 0];
const grid: int32[][] = [[0, 0], [0, 0]];
function row(label: string): void {
	console.log(`${label}: ${trace}`);
	trace = "";
}

try { cells[thrower()] = t("rhs", 7); } catch (e) { trace += "caught,"; }
row("raising index");
try { cells[thrower()] += t("rhs", 7); } catch (e) { trace += "caught,"; }
row("raising index compound");
try { mk().n = thrower(); } catch (e) { trace += "caught,"; }
row("raising value");
cells[t("i", 1)] = t("v", 5);
row("index");
cells[t("i", 1)] += t("v", 5);
row("index compound");
mk().n = t("v", 3);
row("member");
mk().n += t("v", 3);
row("member compound");
grid[t("a", 0)][t("b", 1)] = t("v", 4);
row("nested index");

async function awaited(): Promise<void> {
	cells[t("i", 1)] = await later();
	row("await index");
	cells[t("i", 1)] += await later();
	row("await index compound");
	mk().n = await later();
	row("await member");
	grid[t("a", 0)][t("b", 1)] = await later();
	row("await nested index");
}
await awaited();
