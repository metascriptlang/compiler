interface Pick { k: int32; }
struct Item { n: int32; lod: Pick | null; }
function seen(items: Span<Item>): boolean { return items[0].lod !== null; }
function total(names: Span<string>): int32 { let t = 0; for (const s of names) t += s.length; return t; }
function keep(sink s: string): int32 { return s.length; }
interface Holder { pick: Pick | null; }
function vecParam(): void {
	const h: Holder = { pick: { k: 1 } };
	let items: Vec<Item> = [{ n: 0, lod: h.pick }];
	const pick = items[0].lod;
	console.log(`vecParam ${pick !== null} ${seen(items)}`);
}
function vecLocal(): void {
	let items: Vec<Item> = [{ n: 0, lod: { k: 1 } }];
	const pick = items[0].lod;
	const s: Span<Item> = items;
	console.log(`vecLocal ${pick !== null} ${s[0].lod !== null}`);
}
function vecStrings(): void {
	let names: Vec<string> = ["alpha" + `${names0()}`, "beta"];
	const k = keep(names[0]);
	console.log(`vecStrings ${k} ${total(names)}`);
}
function names0(): int32 { return 0; }
function sizedStrings(): void {
	let names: string[2] = ["alpha" + `${names0()}`, "beta"];
	const k = keep(names[0]);
	console.log(`sizedStrings ${k} ${total(names)}`);
}
function vecSlice(): void {
	let items: Vec<Item> = [{ n: 0, lod: { k: 1 } }, { n: 1, lod: { k: 2 } }];
	const pick = items[0].lod;
	const s: Span<Item> = items;
	console.log(`vecSlice ${pick !== null} ${s[0..1][0].lod !== null}`);
}
function lastUseStillMoves(): void {
	let items: Vec<Item> = [{ n: 0, lod: { k: 1 } }];
	const s: Span<Item> = items;
	const before = s.length;
	const pick = items[0].lod;
	console.log(`lastUseStillMoves ${before} ${pick !== null}`);
}
vecParam();
vecLocal();
vecStrings();
sizedStrings();
vecSlice();
lastUseStillMoves();
