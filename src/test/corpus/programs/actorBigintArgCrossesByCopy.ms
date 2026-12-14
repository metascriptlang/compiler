// @stdout: 1180591620717411303429 1180591620717411303434 1180591620717411303434 7 caught
// @serial
// note: a bigint is an immutable value in TS, so an actor method takes one as an argument and a CALL hands one back, each a copy of its digits (ULTRALOCK V1). The send form, a bigint inside a struct, and an awaited CALL with a bigint argument and reply all run on every lane; a bigint method that throws rejects its reply.
struct Pair { big: bigint; n: int32; }

actor Acc {
	total: bigint = 0n;
	add(v: bigint): void { this.total = this.total + v; }
	addPair(p: Pair): void { this.total = this.total + p.big; }
	plus(v: bigint): bigint { return this.total + v; }
	read(): bigint { return this.total; }
	boom(): bigint { throw new Error("no"); }
}

const a = new Acc();
const huge = 2n ** 70n;
a.add(5n);
a.add(huge);
const first = (await a.read()).toString();
a.addPair({ big: 5n, n: 1 });
const second = (await a.read()).toString();
const third = (await a.plus(0n)).toString();
const small = (await a.plus(-1180591620717411303427n)).toString();
let outcome = "returned";
try { await a.boom(); } catch (e) { outcome = "caught"; }
console.log(`${first} ${second} ${third} ${small} ${outcome}`);
