// @stdout: sum 6 6 6
// @stdout: body 1:98 2:98
// @stdout: helper 1:97 2:97
// @stdout: alias 1:96 2:96
// @stdout: async 1:95 2:95
// @stdout: alias-routes 28:cfg: 28:cfg: 28:cfg: 28:cfg: 28:cfg:
// note: a for-of binding over a module array, or over a local alias of one, borrows its element only when nothing can change the array while the binding is alive; overwriting the element being visited, in the body or through a helper, must leave the binding a live element

class Box { n: int32; constructor(n: int32) { this.n = n; } }

const boxes: Box[] = [new Box(1), new Box(2), new Box(3)];
const shorts: Box[] = [new Box(1), new Box(2)];

function read(b: Box): int32 { return b.n; }
function replaceFirst(b: Box): int32 { shorts[0] = new Box(3); return b.n; }

function sums(): string {
	let direct = 0;
	for (const b of boxes) direct += read(b);
	const xs = boxes;
	let alias = 0;
	for (const b of xs) alias += read(b);
	let inline = 0;
	for (const b of boxes) inline += b.n;
	return `${direct} ${alias} ${inline}`;
}

function overwriteInBody(): string {
	let out = "";
	for (const b of shorts) {
		shorts[0] = new Box(3);
		const reuse = new Box(98);
		out += `${b.n}:${reuse.n} `;
	}
	return out.trim();
}

function overwriteInHelper(): string {
	let out = "";
	for (const b of shorts) {
		replaceFirst(b);
		const reuse = new Box(97);
		out += `${b.n}:${reuse.n} `;
	}
	return out.trim();
}

function overwriteThroughAlias(): string {
	const xs = shorts;
	let out = "";
	for (const b of xs) {
		shorts[0] = new Box(3);
		const reuse = new Box(96);
		out += `${b.n}:${reuse.n} `;
	}
	return out.trim();
}

async function overwriteLater(): Promise<void> {
	await sleepAsync(1);
	shorts[0] = new Box(3);
}

async function overwriteAcrossAwait(): Promise<string> {
	const pending = overwriteLater();
	let out = "";
	for (const b of shorts) {
		await sleepAsync(2);
		const reuse = new Box(95);
		out += `${b.n}:${reuse.n} `;
	}
	await pending;
	return out.trim();
}

class Pack { v: string; constructor(v: string) { this.v = v; } }
const packs: Pack[] = [];
function freshText(): string { return `cfg:${"x".repeat(24)}`; }
function loadPacks(): void {
	while (packs.length > 0) packs.pop();
	packs.push(new Pack(freshText()));
}
function dropPack(): void { packs.pop(); }
function churnPacks(): void {
	const spare: Pack[] = [];
	for (let i = 0; i < 8; i += 1) spare.push(new Pack(freshText()));
}
class Dropper { drop(): void {} }
class PackDropper extends Dropper { drop(): void { packs.pop(); } }
class PackHolder { list: Pack[]; constructor() { this.list = packs; } }

function aliasRoutes(): string {
	const seen: string[] = [];
	loadPacks();
	for (const b of packs) { packs.pop(); churnPacks(); seen.push(`${b.v.length}:${b.v.substring(0, 4)}`); break; }
	loadPacks();
	const viaCallXs = packs;
	for (const b of viaCallXs) { dropPack(); churnPacks(); seen.push(`${b.v.length}:${b.v.substring(0, 4)}`); break; }
	loadPacks();
	const d: Dropper = new PackDropper();
	const viaVirtualXs = packs;
	for (const b of viaVirtualXs) { d.drop(); churnPacks(); seen.push(`${b.v.length}:${b.v.substring(0, 4)}`); break; }
	loadPacks();
	const drop = (): void => { packs.pop(); };
	const viaClosureXs = packs;
	for (const b of viaClosureXs) { drop(); churnPacks(); seen.push(`${b.v.length}:${b.v.substring(0, 4)}`); break; }
	loadPacks();
	const viaHolderXs = packs;
	for (const b of viaHolderXs) { new PackHolder().list.pop(); churnPacks(); seen.push(`${b.v.length}:${b.v.substring(0, 4)}`); break; }
	return seen.join(" ");
}

console.log(`sum ${sums()}`);
console.log(`body ${overwriteInBody()}`);
shorts[0] = new Box(1);
console.log(`helper ${overwriteInHelper()}`);
shorts[0] = new Box(1);
console.log(`alias ${overwriteThroughAlias()}`);
shorts[0] = new Box(1);
console.log(`async ${await overwriteAcrossAwait()}`);
console.log(`alias-routes ${aliasRoutes()}`);
