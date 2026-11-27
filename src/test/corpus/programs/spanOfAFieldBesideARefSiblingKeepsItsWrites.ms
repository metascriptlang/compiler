// @stdout: ref 5 local 5 rebind 5 levels 2 | kept 7 7
// A writable Span of one field keeps the callee's writes when the same call passes a sibling field by ref
// and the callee grows or replaces that sibling; a view whose own field the callee replaces stays kept.
struct LaidGlyph { x: float32; advance: float32; }
struct LayoutBidi { levels: Vec<int32>; lineLevels: Vec<int32>; }
struct TextLayout { glyphs: Vec<LaidGlyph>; bidi: LayoutBidi; }

function reorderRow(glyphs: Span<LaidGlyph>, ref bidi: LayoutBidi): void {
	bidi.lineLevels.push(1);
	for (let k = 0; k < (glyphs.length as int32); k++) {
		bidi.levels.push(k);
		glyphs[k].x = 5.0;
	}
}
function replaceSibling(glyphs: Span<LaidGlyph>, ref bidi: LayoutBidi): void {
	bidi = { levels: [9, 9], lineLevels: [] };
	glyphs[0].x = 5.0;
}
function wrapRef(ref into: TextLayout): void { reorderRow(into.glyphs, into.bidi); }
function rebindRef(ref into: TextLayout): void { replaceSibling(into.glyphs, into.bidi); }
function wrapLocal(): float32 {
	let t: TextLayout = { glyphs: [{ x: 0.0, advance: 1.0 }], bidi: { levels: [], lineLevels: [] } };
	reorderRow(t.glyphs, t.bidi);
	return t.glyphs[0].x;
}

function churn(): int32 {
	const nums: int32[][] = [];
	for (let i = 0; i < 64; i++) nums.push([9, 9, 9, 9, 9, 9, 9, 9]);
	return nums.length;
}
struct Shared { xs: int32[]; n: int32; }
function replaceThenRead(v: Readonly<Span<int32>>, ref whole: Shared): int32 {
	whole.xs = [1, 1];
	churn();
	return v[0];
}
function keptRef(ref s: Shared): int32 { return replaceThenRead(s.xs, s); }
function keptLocal(): int32 {
	let s: Shared = { xs: [7, 8], n: 0 };
	return replaceThenRead(s.xs, s);
}

let l: TextLayout = { glyphs: [{ x: 0.0, advance: 1.0 }], bidi: { levels: [], lineLevels: [] } };
wrapRef(l);
const r = l.glyphs[0].x;
let m: TextLayout = { glyphs: [{ x: 0.0, advance: 1.0 }], bidi: { levels: [], lineLevels: [] } };
rebindRef(m);
let gs: Shared = { xs: [7, 8], n: 0 };
console.log(`ref ${r} local ${wrapLocal()} rebind ${m.glyphs[0].x} levels ${m.bidi.levels.length} | kept ${keptRef(gs)} ${keptLocal()}`);
