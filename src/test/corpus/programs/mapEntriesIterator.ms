// @stdout: pairs a=1 b=2 c=3
// @stdout: chain 20,30
// @stdout: keys a,b,c
// @stdout: values 1,2,3
// @stdout: set 9
// @stdout: setEntries 1:1 2:2 3:3
// @stdout: stored a=1 b=2 done
// @stdout: spread b,c
function pairs(m: Map<string, int32>): string {
	let out = "pairs";
	for (const [k, v] of m.entries()) out += ` ${k}=${v}`;
	return out;
}

function chain(m: Map<string, int32>): int32[] {
	return m.entries().filter(([k, v]) => v > 1).map(([k, v]) => v * 10).toArray();
}

function keyList(m: Map<string, int32>): string[] {
	return m.keys().toArray();
}

function valueList(m: Map<string, int32>): int32[] {
	return m.values().toArray();
}

function setSum(s: Set<int32>): int32 {
	return s.values().map((v) => v + 1).reduce((acc: int32, v) => acc + v, 0 as int32);
}

const m = new Map<string, int32>();
m.set("a", 1);
m.set("b", 2);
m.set("c", 3);
console.log(pairs(m));
console.log("chain", chain(m).join(","));
console.log("keys", keyList(m).join(","));
console.log("values", valueList(m).join(","));

const s = new Set<int32>();
s.add(1);
s.add(2);
s.add(3);
console.log("set", setSum(s));
let both = "setEntries";
for (const [k, v] of s.entries()) both += ` ${k}:${v}`;
console.log(both);

const it = m.entries();
const first = it.next();
const second = it.next();
let line = "stored";
if (!first.done) line += ` ${first.value[0]}=${first.value[1]}`;
if (!second.done) line += ` ${second.value[0]}=${second.value[1]}`;
line += " done";
console.log(line);

const rest = [...m.keys()].slice(1);
console.log("spread", rest.join(","));
