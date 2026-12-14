// @stdout: 3,2,1 5 5,0,0,1,9
// note: the result of sort, reverse and fill on a T[] is the array itself and stays writable, as in TypeScript: a chained mutator, a push through the result, a local bound to it and an element store through it all reach the receiver.
const a: number[] = [3, 1, 2];
const chained = a.sort().reverse().join(",");
a.fill(0).push(1);
const b = a.sort();
b.push(9);
const n = a.length;
a.sort()[0] = 5;
console.log(`${chained} ${n} ${a.join(",")}`);
