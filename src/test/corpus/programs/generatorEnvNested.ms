// @stdout: x6,x6b|x7,x7b|x8,x8m|x9,x9b|x6,x6b|x4
const out: string[] = [];

function viaLocal(): Iterator<string> {
	const s = "x" + (6).toString();
	function mid(): Iterator<string> {
		function* g(): Iterator<string> { yield s; yield s + "b"; }
		return g();
	}
	return mid();
}
function viaParam(s: string): Iterator<string> {
	function mid(): Iterator<string> {
		function* g(): Iterator<string> { yield s; yield s + "b"; }
		return g();
	}
	return mid();
}
function viaMidLocal(): Iterator<string> {
	const s = "x" + (8).toString();
	function mid(): Iterator<string> {
		const t = s + "m";
		function* g(): Iterator<string> { yield s; yield t; }
		return g();
	}
	return mid();
}
function viaThree(): Iterator<string> {
	const s = "x" + (9).toString();
	function outer(): Iterator<string> {
		function mid(): Iterator<string> {
			function* g(): Iterator<string> { yield s; yield s + "b"; }
			return g();
		}
		return mid();
	}
	return outer();
}
function viaOneLevelThenNext(): Iterator<string> {
	const s = "x" + (4).toString();
	function* g(): Iterator<string> { yield s; }
	return g();
}

function forOf(it: Iterator<string>): string {
	const parts: string[] = [];
	for (const v of it) parts.push(v);
	return parts.join(",");
}
function viaForOf(): string {
	const parts: string[] = [];
	for (const v of viaLocal()) parts.push(v);
	return parts.join(",");
}

out.push(viaForOf());
const p: string[] = [];
for (const v of viaParam("x" + (7).toString())) p.push(v);
out.push(p.join(","));
const m: string[] = [];
for (const v of viaMidLocal()) m.push(v);
out.push(m.join(","));
const th: string[] = [];
for (const v of viaThree()) th.push(v);
out.push(th.join(","));
const held = viaLocal();
const h: string[] = [];
for (let r = held.next(); !r.done; r = held.next()) h.push(r.value);
out.push(h.join(","));
out.push(forOf(viaOneLevelThenNext()));
console.log(out.join("|"));
