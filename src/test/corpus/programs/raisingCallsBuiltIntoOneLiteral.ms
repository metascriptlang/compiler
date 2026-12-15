// @skip-js: user lifecycle hooks run where the DRC runs; JS has no destructors
// @xfail(raiser): the Raiser still binds each raising call of a literal to its own temporary (inbox 2026-12-07-a-raising-call-temporary-held-across-a-second-raise-runs-the-hook-on-zeros)
// @stdout: twoCalls: R1 R2;
// @stdout: intoSink: R3 sunk4;
// @stdout: raiseMid: R0 R6 caught;
// @stdout: retLit: R5 got6;
// @stdout: arrArg: R1 R2;
// @stdout: arrRaise: R0 R7 caught;
// @stdout: nestedSink: R3 sunk4;
// @stdout: namedInArray: Nn1;
// @stdout: namedIntoSink: Nm2 sunkm2;
struct R { id: int32; }
struct Pair { a: R; b: R; }
struct One { r: R; n: int32; }
struct Named { text: string; }
let seen: string = "";
function onDestroy(this r: R): void { seen += ` R${r.id}`; }
function onDestroy(this n: Named): void { seen += ` N${n.text}`; }
function mk(id: int32): R {
	if (id > 100) throw new Error("id out of range");
	return { id: id };
}
function num(n: int32): int32 {
	if (n > 100) throw new Error("n out of range");
	return n;
}
function takePair(p: Pair): void { }
function sinkOne(sink o: One): void { seen += ` sunk${o.n}`; }
function takeArr(xs: R[2]): void { }
function twoCalls(): void { takePair({ a: mk(1), b: mk(2) }); }
function intoSink(): void { sinkOne({ r: mk(3), n: num(4) }); }
function raiseMid(): void { takePair({ a: mk(6), b: mk(200) }); }
function made(): One { return { r: mk(5), n: num(6) }; }
function retLit(): void { const o = made(); seen += ` got${o.n}`; }
function arrArg(): void { takeArr([mk(1), mk(2)]); }
function arrRaise(): void { takeArr([mk(7), mk(300)]); }
function nestedSink(): void { sinkOne({ r: mk(num(3)), n: num(4) }); }
function takeNamed(xs: Named[]): void { }
function sinkNamed(sink n: Named): void { seen += ` sunk${n.text}`; }
function namedInArray(): void { takeNamed([{ text: "n" + String(num(1)) }]); }
function namedIntoSink(): void { sinkNamed({ text: "m" + String(num(2)) }); }
function report(name: string, f: () => void): void {
	seen = "";
	try { f(); } catch (e) { seen += " caught"; }
	const order = seen.trim().split(" ");
	order.sort();
	console.log(`${name}: ${order.join(" ")};`);
}
report("twoCalls", twoCalls);
report("intoSink", intoSink);
report("raiseMid", raiseMid);
report("retLit", retLit);
report("arrArg", arrArg);
report("arrRaise", arrRaise);
report("nestedSink", nestedSink);
report("namedInArray", namedInArray);
report("namedIntoSink", namedIntoSink);
