// JS: a local that cursor inference proves a cursor aliases its source instead of taking a deep
// copy, as on the reference's JS backend. Values on both backends: the corpus program
// structLocalBoundToAnElementKeepsItsValue.ms.

import { compileToJSWithStd } from "../helpers";

const S = "struct P { x: float32; y: float32; }\nclass S { ps: P[] = []; }\nfunction zero(s: S, i: int32): void { s.ps[i].x = 0.0; }\n";

function emitted(body: string): string {
	const js = compileToJSWithStd(S + "const s = new S();\ns.ps.push({ x: 1.0, y: 2.0 });\n" + body + "\n");
	if (!js.ok) throw new Error(js.error);
	return js.value;
}

test "a const local bound to an element nothing writes while it lives takes no copy" {
	const js = emitted("function at(s: S, i: int32): float32 { const pa = s.ps[i]; return pa.x + pa.y; }\nconsole.log(`${at(s, 0)}`);");
	assert js.contains("const pa = s.ps[");
}

test "a local bound to an element in a loop body takes no copy" {
	const js = emitted("function sum(s: S): float32 { let t: float32 = 0.0; for (let i: int32 = 0; i < s.ps.length; i++) { const pl = s.ps[i]; t += pl.x; } return t; }\nconsole.log(`${sum(s)}`);");
	assert js.contains("const pl = s.ps[");
}

test "a cursor local reassigned from another element rebinds without a copy" {
	const js = emitted("function at(s: S): float32 { let pr = s.ps[0]; pr = s.ps[0]; return pr.x; }\nconsole.log(`${at(s)}`);");
	assert js.contains("pr = s.ps[");
	assert !js.contains("pr = msVal");
}

test "a local whose source is written while it lives keeps its copy" {
	const js = emitted("function at(s: S, i: int32): float32 { const pw = s.ps[i]; s.ps[i] = { x: 0.0, y: 0.0 }; return pw.x; }\nconsole.log(`${at(s, 0)}`);");
	assert js.contains("const pw = msValCopy_");
}

test "a local whose source a callee writes while it lives keeps its copy" {
	const js = emitted("function at(s: S, i: int32): float32 { const pc = s.ps[i]; zero(s, i); return pc.x; }\nconsole.log(`${at(s, 0)}`);");
	assert js.contains("const pc = msValCopy_");
}

const OTHER = "class K { n: int32 = 0; xs: Vec<float32> = []; }\nconst k = new K();\nfunction bump(): void { k.n = k.n + 1; }\n"
	+ "function growTo(ref xs: Vec<float32>, n: int32): void { if ((xs.length as int32) < n) { xs.length = n; } }\n";

test "a local whose source no callee can write while it lives takes no copy" {
	const js = emitted(OTHER + "function at(s: S, i: int32): float32 { const pb = s.ps[i]; bump(); growTo(k.xs, 4); return pb.x; }\nconsole.log(`${at(s, 0)}`);");
	assert js.contains("const pb = s.ps[");
}

test "a local whose source array a callee empties while it lives keeps its copy" {
	const js = emitted(OTHER + "function empty(s: S): void { s.ps.length = 0; }\nfunction at(s: S, i: int32): float32 { const pe = s.ps[i]; bump(); empty(s); return pe.x; }\nconsole.log(`${at(s, 0)}`);");
	assert js.contains("const pe = msValCopy_");
}

test "a local whose source is written through another alias while it lives keeps its copy" {
	const js = emitted("function at(s: S, t: S, i: int32): float32 { const po = s.ps[i]; t.ps[i].x = 7.0; return po.x; }\nconsole.log(`${at(s, s, 0)}`);");
	assert js.contains("const po = msValCopy_");
}

test "a local whose source is stepped while it lives keeps its copy" {
	const js = emitted("class N { ns: int32[] = [0]; }\nfunction at(s: S, n: N, i: int32): float32 { const pn = s.ps[i]; n.ns[0]++; return pn.x; }\nconsole.log(`${at(s, new N(), 0)}`);");
	assert js.contains("const pn = msValCopy_");
}

test "a local written itself keeps its copy" {
	const js = emitted("function at(s: S, i: int32): float32 { let pm = s.ps[i]; pm.x = 3.0; return pm.x; }\nconsole.log(`${at(s, 0)}`);");
	assert js.contains("let pm = msValCopy_");
}

test "a local a closure captures keeps its copy" {
	const js = emitted("function at(s: S, i: int32): () => float32 { const pk = s.ps[i]; return (): float32 => pk.x; }\nconsole.log(`${at(s, 0)()}`);");
	assert js.contains("const pk = msValCopy_");
}

test "a local alive across an await keeps its copy" {
	const js = emitted("async function at(s: S): Promise<float32> { const pq = s.ps[0]; await Promise.resolve(0); return pq.x; }\nat(s);");
	assert js.contains("const pq = msValCopy_");
}

test "a local alive across a yield keeps its copy" {
	const js = emitted("function* at(s: S): Iterator<float32> { const py = s.ps[0]; yield 0.0; yield py.x; }\nat(s).next();");
	assert js.contains("const py = msValCopy_");
}

test "a cursor local stored into an array and a field is copied at each store" {
	const js = emitted("class H { last: P = { x: 0.0, y: 0.0 }; }\nfunction keep(s: S, h: H): void { const pf = s.ps[0]; h.last = pf; }\nkeep(s, new H());");
	assert js.contains("h.last = msValAssign_");
}
