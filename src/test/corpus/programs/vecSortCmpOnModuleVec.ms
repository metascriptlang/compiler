// @stdout: 1,2,3 1,2,3 a,b,c 3,2,1
// note: sort with a comparator on a module-level Vec of numbers, int32 and strings, then a descending sort of the same Vec, reorders the Vec itself on every lane.
let nums: Vec<number> = [3, 1, 2];
let ints: Vec<int32> = [3, 1, 2];
let words: Vec<string> = ["c", "a", "b"];
nums.sort((a, b) => a - b);
ints.sort((a, b) => a - b);
words.sort((a, b) => a < b ? -1 : a > b ? 1 : 0);
const first = `${nums.join(",")} ${ints.join(",")} ${words.join(",")}`;
ints.sort((a, b) => b - a);
console.log(`${first} ${ints.join(",")}`);
