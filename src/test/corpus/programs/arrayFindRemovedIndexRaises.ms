// @stdout: findIndex visited 0 1 then: the length of the array changed while iterating over it
// @stdout: find visited a b then: the length of the array changed while iterating over it
// @stdout: findLast visited 5 then: the length of the array changed while iterating over it
// @stdout: findLastIndex visited 5 then: the length of the array changed while iterating over it
// @stdout: some 0 1 · filter 0,1 · find before its next index 1 · grown findIndex -1 after 3
// note: TS passes `undefined` to a find callback for an index the callback removed; no element type holds it, so the find family raises the for-of message, while some and filter skip the removed tail as TS does.

function trace(name: string, run: (cut: () => void, seen: string[]) => void, cut: () => void): void {
	const seen: string[] = [];
	try {
		run(cut, seen);
		console.log(name + " finished " + seen.join(" "));
	} catch (e) {
		console.log(name + " visited " + seen.join(" ") + " then: " + e.message);
	}
}

let nums: int32[] = [];
const fresh = (): void => { nums = [0, 1, 2, 3, 4, 5]; };
const cutNums = (): void => { while (nums.length > 2) nums.pop(); };

fresh();
trace("findIndex", (cut, seen) => { nums.findIndex((x: int32, i: number): boolean => { seen.push(`${x}`); cut(); return false; }); }, cutNums);

const words: string[] = ["a", "b", "c", "d"];
trace("find", (cut, seen) => { words.find((w: string, i: number): boolean => { seen.push(w); cut(); return false; }); }, (): void => { while (words.length > 2) words.pop(); });

fresh();
trace("findLast", (cut, seen) => { nums.findLast((x: int32, i: number): boolean => { seen.push(`${x}`); cut(); return false; }); }, cutNums);
fresh();
trace("findLastIndex", (cut, seen) => { nums.findLastIndex((x: int32, i: number): boolean => { seen.push(`${x}`); cut(); return false; }); }, cutNums);

fresh();
const someSeen: number[] = [];
nums.some((x: int32, i: number): boolean => { someSeen.push(i); cutNums(); return false; });
fresh();
const kept = nums.filter((x: int32, i: number): boolean => { cutNums(); return true; });
fresh();
const early = nums.find((x: int32, i: number): boolean => { cutNums(); return i == 1; });
const grown: int32[] = [1, 2, 3];
let grownCalls = 0;
const grownAt = grown.findIndex((x: int32, i: number): boolean => { grownCalls += 1; grown.push(x); return false; });
console.log(`some ${someSeen.join(" ")} · filter ${kept.join(",")} · find before its next index ${early} · grown findIndex ${grownAt} after ${grownCalls}`);
