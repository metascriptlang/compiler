// @stdout: view-read-after-element-sink string=alpha0 binding=alpha0 struct=alpha0:7 class=alpha0 field=alpha0 nested=alpha0 viewOfView=alpha0 param=alpha0 structParam=alpha0:7 classParam=alpha0 before=alpha0 loop=alpha00 loop=alpha01 branchAfter=alpha0 branchElse=alpha0 kept=alpha0,alpha0,alpha0:7,alpha0,alpha0,alpha0,alpha0,alpha0,alpha0:7,alpha0,alpha0,alpha00,alpha01,alpha0,alpha0
struct Rec { n: string; k: int32 }
struct Holder { v: Vec<string>; tag: int32 }
class Box { n: string; constructor(n: string) { this.n = n; } }

let out = "view-read-after-element-sink";
const kept: string[] = [];
function say(name: string, text: string): void { out += ` ${name}=${text}`; }

function keepString(sink v: string): void { kept.push(v); }
function keepRec(sink v: Rec): void { kept.push(`${v.n}:${v.k}`); }
function keepBox(sink v: Box): void { kept.push(v.n); }
function showString(s: Span<string>, sink v: string): void { say("param", s[0]); kept.push(v); }
function showRec(s: Span<Rec>, sink v: Rec): void { say("structParam", `${s[0].n}:${s[0].k}`); kept.push(`${v.n}:${v.k}`); }
function showBox(s: Span<Box>, sink v: Box): void { say("classParam", s[0].n); kept.push(v.n); }

function stringElement(x: string): void {
	let names: Vec<string> = ["alpha" + x, "beta" + x];
	const s: Span<string> = names;
	keepString(names[0]);
	say("string", s[0]);
}

function bindingElement(x: string): void {
	let names: Vec<string> = ["alpha" + x, "beta" + x];
	const s: Span<string> = names;
	const t = names[0];
	kept.push(t);
	say("binding", s[0]);
}

function structElement(x: string): void {
	let rows: Vec<Rec> = [{ n: "alpha" + x, k: 7 }, { n: "beta" + x, k: 8 }];
	const s: Span<Rec> = rows;
	keepRec(rows[0]);
	say("struct", `${s[0].n}:${s[0].k}`);
}

function classElement(x: string): void {
	let boxes: Vec<Box> = [new Box("alpha" + x), new Box("beta" + x)];
	const s: Span<Box> = boxes;
	keepBox(boxes[0]);
	say("class", s[0].n);
}

function fieldElement(x: string): void {
	let h: Holder = { v: ["alpha" + x, "beta" + x], tag: 1 };
	const s: Span<string> = h.v;
	keepString(h.v[0]);
	say("field", s[0]);
}

function nestedElement(x: string): void {
	let rows: Vec<Vec<string>> = [["alpha" + x], ["beta" + x]];
	const s: Span<Vec<string>> = rows;
	keepString(rows[0][0]);
	say("nested", s[0][0]);
}

function viewOfView(x: string): void {
	let names: Vec<string> = ["alpha" + x, "beta" + x];
	const s: Span<string> = names;
	const t: Span<string> = s;
	keepString(names[0]);
	say("viewOfView", t[0]);
}

function stringParam(x: string): void {
	let names: Vec<string> = ["alpha" + x, "beta" + x];
	showString(names, names[0]);
}

function structParam(x: string): void {
	let rows: Vec<Rec> = [{ n: "alpha" + x, k: 7 }, { n: "beta" + x, k: 8 }];
	showRec(rows, rows[0]);
}

function classParam(x: string): void {
	let boxes: Vec<Box> = [new Box("alpha" + x), new Box("beta" + x)];
	showBox(boxes, boxes[0]);
}

function readBefore(x: string): void {
	let names: Vec<string> = ["alpha" + x, "beta" + x];
	const s: Span<string> = names;
	say("before", s[0]);
	keepString(names[0]);
}

function loopFresh(x: string): void {
	for (let i = 0; i < 2; i++) {
		let names: Vec<string> = ["alpha" + x + i, "beta" + x];
		const s: Span<string> = names;
		keepString(names[0]);
		say("loop", s[0]);
	}
}

function readInOneBranchAfter(x: string, c: boolean): void {
	let names: Vec<string> = ["alpha" + x, "beta" + x];
	const s: Span<string> = names;
	keepString(names[0]);
	if (c) say("branchAfter", s[0]);
}

function moveInOtherBranch(x: string, c: boolean): void {
	let names: Vec<string> = ["alpha" + x, "beta" + x];
	const s: Span<string> = names;
	if (c) keepString(names[0]);
	else say("branchElse", s[0]);
}

const x = `${Date.now() % 1}`;
stringElement(x);
bindingElement(x);
structElement(x);
classElement(x);
fieldElement(x);
nestedElement(x);
viewOfView(x);
stringParam(x);
structParam(x);
classParam(x);
readBefore(x);
loopFresh(x);
readInOneBranchAfter(x, x == "0");
moveInOtherBranch(x, x != "0");
moveInOtherBranch(x, x == "0");
console.log(out + " kept=" + kept.join(","));
