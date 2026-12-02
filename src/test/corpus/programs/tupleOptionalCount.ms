// @stdout: one:1:["a"]
// @stdout: both:2:["a",5]
// @stdout: three:1:2:3:["a"]|["a",1]|["a",1,true]
// @stdout: rest:1:2
// @stdout: call:1:1
// @stdout: parsed:1:none
// @stdout: parsed:2:5
// @stdout: parsed3:3:["a",null,true]
// @stdout: short:value: expected between 1 and 2 elements, got 0
// @stdout: long:value: expected between 1 and 2 elements, got 3; field '[0]': expected string, got null
// note: a tuple's count is the position of its last slot that is not null, never below its required count, because a
// slot written null and a slot left out are the same absent value; JSON.stringify writes that many slots, and
// JSON.parse takes an array of the required count up to the full count and reads the missing optional slots as null.
let calls: int32 = 0;
function make(): [string, number?] { calls += 1; return ["m"]; }
function go(...args: [string, number?]): number { return args.length; }

const one: [string, number?] = ["a"];
const both: [string, number?] = ["a", 5];
const w: [string, number?, boolean?] = ["a"];
const x: [string, number?, boolean?] = ["a", 1];
const y: [string, number?, boolean?] = ["a", 1, true];
console.log("one:" + one.length.toString() + ":" + JSON.stringify(one));
console.log("both:" + both.length.toString() + ":" + JSON.stringify(both));
console.log("three:" + w.length.toString() + ":" + x.length.toString() + ":" + y.length.toString() + ":" + JSON.stringify(w) + "|" + JSON.stringify(x) + "|" + JSON.stringify(y));
console.log("rest:" + go("a").toString() + ":" + go("a", 2).toString());
console.log("call:" + make().length.toString() + ":" + calls.toString());

const a = JSON.parse<[string, number?]>("[\"a\"]");
if (a.ok) console.log("parsed:" + a.value.length.toString() + ":" + (a.value[1] == null ? "none" : a.value[1].toString()));
const b = JSON.parse<[string, number?]>("[\"a\",5]");
if (b.ok) console.log("parsed:" + b.value.length.toString() + ":" + (b.value[1] == null ? "none" : b.value[1].toString()));
const c = JSON.parse<[string, number?, boolean?]>("[\"a\",null,true]");
if (c.ok) console.log("parsed3:" + c.value.length.toString() + ":" + JSON.stringify(c.value));
const short = JSON.parse<[string, number?]>("[]");
if (!short.ok) console.log("short:" + short.error.split(";")[0]);
const long = JSON.parse<[string, number?]>("[\"a\",5,6]");
if (!long.ok) console.log("long:" + long.error);
