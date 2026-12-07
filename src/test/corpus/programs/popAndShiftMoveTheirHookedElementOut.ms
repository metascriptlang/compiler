// @stdout: popVec b 1 copies+0 destroys+0 | shiftVec a 2 bc copies+0 destroys+0 | popArr b 1 copies+0 destroys+0 | shiftArr a 2 bc copies+0 destroys+0
struct B { name: string; }
let copies = 0;
let destroys = 0;
function onDestroy(this ref b: B): void { destroys += 1; }
function onCopy(this ref d: B, s: B): void { copies += 1; d.name = s.name; }
function tally(label: string): string { return `${label}=${copies}/${destroys}`; }
function make(n: string): B { return { name: n }; }
function popVec(): string {
	let list: Vec<B> = [];
	list.push(make("a"));
	list.push(make("b"));
	const base = copies;
	const baseD = destroys;
	const last = list.pop();
	return `popVec ${last.name} ${list.length} copies+${copies - base} destroys+${destroys - baseD}`;
}
function shiftVec(): string {
	let list: Vec<B> = [];
	list.push(make("a"));
	list.push(make("b"));
	list.push(make("c"));
	const base = copies;
	const baseD = destroys;
	const first = list.shift();
	return `shiftVec ${first.name} ${list.length} ${list[0].name}${list[1].name} copies+${copies - base} destroys+${destroys - baseD}`;
}
function popArr(): string {
	let list: B[] = [make("a"), make("b")];
	const base = copies;
	const baseD = destroys;
	const last = list.pop();
	return `popArr ${last.name} ${list.length} copies+${copies - base} destroys+${destroys - baseD}`;
}
function shiftArr(): string {
	let list: B[] = [make("a"), make("b"), make("c")];
	const base = copies;
	const baseD = destroys;
	const first = list.shift();
	return `shiftArr ${first.name} ${list.length} ${list[0].name}${list[1].name} copies+${copies - base} destroys+${destroys - baseD}`;
}
const out: string[] = [popVec(), shiftVec(), popArr(), shiftArr()];
console.log(out.join(" | "));
