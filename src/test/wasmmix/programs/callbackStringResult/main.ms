// @stdout: [n7] 2
// @stdout: 0:0 2:165 2:10236 100:12000 40:204720 5000:1165000 5:55590
// @stdout: 97,55296,98,0,99
// @stdout: 6 9,2,3
// @stdout: 33554432 9,2,3
// @stdout: caught no name
// @stdout: kept 3
// @stdout: []
import {
	named,
	measured,
	echoed,
	viewed,
	caught,
	listen,
	fire,
	forget,
} from "./callbackStringResultWasm";

function repeated(unit: string, count: int32): string {
	let out = "";
	for (let i = 0; i < count; i += 1) out += unit;
	return out;
}

const samples: string[] = [
	"",
	"n7",
	"é✓",
	repeated("x", 100),
	repeated("é✓", 20),
	repeated("é", 5000),
	"a\uD800b\0c",
];
console.log(named(7, (n: int32): string => `n${n}`));
console.log(measured(samples.length, (i: int32): string => samples[i]));

const edges = echoed((): string => "a\uD800b\0c");
const codes: string[] = [];
for (let i = 0; i < edges.length; i += 1) codes.push(`${edges.charCodeAt(i)}`);
console.log(codes.join(","));

console.log(viewed((xs: Span<int32>): string => {
	xs[0] = 9;
	return `sum ${xs[0] + xs[1] + xs[2]}`;
}));
let big = "x";
while (big.length < 30000000) big += big;
console.log(viewed((xs: Span<int32>): string => {
	xs[0] = 9;
	return big;
}));

console.log(caught((n: int32): string => {
	throw new Error("no name");
}));
listen((n: int32): string => `kept ${n}`);
console.log(fire(3));
forget();
console.log(`[${fire(4)}]`);
