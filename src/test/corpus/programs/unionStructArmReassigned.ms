// @stdout: local 0 1 r=end
// @stdout: frame 0 1 r=end
// @stdout: field 0 r=end
// @stdout: async 0 1 r=end
struct Go { done: false; value: int32; }
struct Stop { done: true; value: string; }
type Step = Go | Stop;
struct Holder { step: Step; }

function step(i: int32): Step {
	if (i < 2) {
		const g: Go = { done: false, value: i };
		return g;
	}
	const s: Stop = { done: true, value: "end" };
	return s;
}

let i: int32 = 0;
let s = step(i);
let local = "local";
while (!s.done) {
	local += " " + s.value;
	i++;
	s = step(i);
}
console.log(local + " r=" + s.value);

function* walk(): Iterator<string> {
	let k: int32 = 0;
	let t = step(k);
	while (!t.done) {
		yield " " + t.value;
		k++;
		t = step(k);
	}
	yield " r=" + t.value;
}
let frame = "frame";
for (const part of walk()) frame += part;
console.log(frame);

let h: Holder = { step: step(0) };
let field = "field";
if (!h.step.done) field += " " + h.step.value;
h.step = step(5);
if (h.step.done) field += " r=" + h.step.value;
console.log(field);

async function later(n: int32): Promise<Step> {
	return step(n);
}

async function main(): Promise<void> {
	let n: int32 = 0;
	let a = await later(n);
	let line = "async";
	while (!a.done) {
		line += " " + a.value;
		n++;
		a = await later(n);
	}
	console.log(line + " r=" + a.value);
}

main();
