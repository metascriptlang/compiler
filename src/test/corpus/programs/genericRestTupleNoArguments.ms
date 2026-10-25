// @stdout: zero:[]
// @stdout: one:["a"]
// @stdout: two:["a",1]
// @stdout: head:[]
// @stdout: tail:[7]
// note: a rest parameter typed by a tuple type parameter takes the tuple of its arguments, and a call
// with no argument for it gets the zero-length tuple: zero, one, two arguments, and after a fixed one.
function seen<A extends unknown[]>(...args: A): string { return JSON.stringify(args); }
function after<A extends unknown[]>(first: string, ...args: A): string { return JSON.stringify(args); }

console.log("zero:" + seen());
console.log("one:" + seen("a"));
console.log("two:" + seen("a", 1));
console.log("head:" + after("h"));
console.log("tail:" + after("h", 7));
