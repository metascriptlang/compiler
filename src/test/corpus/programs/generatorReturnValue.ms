// @stdout: steps v1 v2 r=done
// @stdout: delegated d1 d2 r=done:inner-ret
// @stdout: for 1 2
// @stdout: inferred 1 7
// @stdout: early 1 r=stop
// @stdout: finally f1 fin r=kept
// @stdout: sent 10 r=ok:5
// @stdout: after true
// @stdout: hand 01 r=hand
// @stdout: helpers 20,30 spread 1,2,3 from 1,2 pair 12 param 6 slot 10
function* g(): Generator<int32, string, void> {
	yield 1;
	yield 2;
	return "done";
}

function* inner(): Generator<int32, string, void> {
	yield 1;
	return "inner-ret";
}

function* outer(): Generator<int32, string, void> {
	const r = yield* inner();
	yield 2;
	return "done:" + r;
}

function* inferred() {
	yield 1;
	return 7;
}

function* early(stop: boolean): Generator<int32, string, void> {
	yield 1;
	if (stop) return "stop";
	yield 2;
	return "end";
}

const order: string[] = [];

function* guarded(): Generator<int32, string, void> {
	try {
		yield 1;
		return "kept";
	} finally {
		order.push("fin");
	}
}

function* adder(): Generator<int32, string, int32> {
	const n = yield 10;
	return "ok:" + n;
}

function steps(it: Generator<int32, string, void>): string {
	let out = "";
	let r = it.next();
	while (!r.done) {
		out += "v" + r.value + " ";
		r = it.next();
	}
	return out + "r=" + r.value;
}

console.log("steps " + steps(g()));

let line = "";
const d = outer();
let dr = d.next();
while (!dr.done) {
	line += "d" + dr.value + " ";
	dr = d.next();
}
console.log("delegated " + line + "r=" + dr.value);

let seen = "";
for (const x of g()) seen += " " + x;
console.log("for" + seen);

const inf = inferred();
const i1 = inf.next();
const i2 = inf.next();
if (!i1.done && i2.done) console.log("inferred " + i1.value + " " + i2.value);

const e = early(true);
const e1 = e.next();
const e2 = e.next();
if (!e1.done && e2.done) console.log("early " + e1.value + " r=" + e2.value);

const f = guarded();
const f1 = f.next();
const f2 = f.next();
if (!f1.done && f2.done) console.log("finally f" + f1.value + " " + order.join(",") + " r=" + f2.value);

const s = adder();
const s1 = s.next(0);
const s2 = s.next(5);
if (!s1.done && s2.done) console.log("sent " + s1.value + " r=" + s2.value);

const after = g();
for (let k = 0; k < 3; k++) after.next();
console.log("after " + after.next().done);

function stepOf(i: int32): IteratorYieldResult<int32> | IteratorReturnResult<string> {
	if (i < 2) return { done: false, value: i };
	return { done: true, value: "hand" };
}

let hand = "";
let k = 0;
let h = stepOf(k);
while (!h.done) {
	hand += h.value;
	k++;
	h = stepOf(k);
}
console.log("hand " + hand + " r=" + h.value);

function* upTo(n: int32): Generator<int32, string, void> {
	for (let i: int32 = 1; i <= n; i++) yield i;
	return "end";
}

function takes(it: Iterator<int32>): int32 {
	let sum: int32 = 0;
	let r = it.next();
	while (!r.done) {
		sum += r.value;
		r = it.next();
	}
	return sum;
}

const mapped = upTo(3).map((x) => x * 10).filter((x) => x > 10).toArray();
const spread = [...upTo(3)];
const from = Array.from(upTo(2));
const [pa, pb] = upTo(3);
const asIter: Iterator<int32> = upTo(4);
console.log("helpers " + mapped.join(",") + " spread " + spread.join(",") + " from " + from.join(",") + " pair " + pa + pb + " param " + takes(upTo(3)) + " slot " + takes(asIter));
