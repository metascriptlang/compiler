// @exit: 1
// @stdout: some 0 1 · filter 0,1 · find before its next index 1 · grown findIndex -1 after 3
// @stdout: findIndex visits 0
// @stdout: Error: unreachable: the length of the array changed while iterating over it
// @ledger-slack(int32_tArrayRefCell) 5
// note: TS passes `undefined` to a find callback for an index the callback removed; no element type holds it, so findIndex stops the program as a failed run-time check, inside a `try` too, while some and filter skip the removed tail as TS does.

let nums: int32[] = [];
const fresh = (): void => { nums = [0, 1, 2, 3, 4, 5]; };
const cutNums = (): void => { while (nums.length > 2) nums.pop(); };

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

fresh();
try {
	nums.findIndex((x: int32, i: number): boolean => { console.log(`findIndex visits ${x}`); cutNums(); return false; });
	console.log("not reached");
} catch (e) {
	console.log("caught " + e.message);
}
console.log("after");
