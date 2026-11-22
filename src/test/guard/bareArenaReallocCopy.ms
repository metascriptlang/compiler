// GUARD-OS bare
// GUARD-ASAN
// A freestanding realloc copies only the old block's bytes, as an allocator that knows each block's
// size does, so a grown array, Map, Set or string never copies from the block it lands in (an SBF
// program aborts on such a copy with "Overlapping copy"). RED MEANS a freestanding program that grows
// these collections crashes or, under ASan with LSan, leaks or touches memory it does not own. Under
// ASan the managed heap is libc's (runtime/allocator.h), so the arena's copy length is pinned by
// allocatorZeroOnlyWhenDirty instead: a realloc copying the new size went red there and stayed green
// here (2026-11-22).
function main(): void {
	const xs: int32[] = [];
	for (let i: int32 = 0; i < 100; i++) xs.push(i);
	const m = new Map<int32, int32>();
	for (let i: int32 = 0; i < 40; i++) m.set(i, i * 2);
	m.delete(3);
	m.set(3, 99);
	const s = new Set<int32>();
	for (let i: int32 = 0; i < 40; i++) s.add(i);
	s.delete(5);
	s.add(5);
	let text = "";
	for (let i: int32 = 0; i < 30; i++) text += "ab";
	let sum: int32 = 0;
	for (const x of xs) sum += x;
	const got: int32 = m.get(3) ?? 0;
	if (sum == 4950 && m.size == 40 && got == 99 && s.size == 40 && s.has(5) && text.length == 60) console.log("GUARD-OK");
}
main();
