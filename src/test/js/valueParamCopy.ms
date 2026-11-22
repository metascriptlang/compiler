import { compileToJS } from "../helpers";

const VEC2 = "struct Vec2 { x: float32; y: float32; }\nfunction vec2(x: float32, y: float32): Vec2 { return { x: x, y: y }; }\nfunction sum(x: float32, y: float32): float32 { return x + y; }\n";

test "a struct parameter of a routine whose calls write no struct is not copied on entry" {
	const js = compileToJS(VEC2
		+ "function a2(p: Vec2): float32 { return sum(p.x, p.y); }\n"
		+ "function a3(p: Vec2): Vec2 { return vec2(p.x, p.y); }\n"
		+ "function a5(p: Vec2): float32 { const q = vec2(1.0, 2.0); return p.x + q.x; }\n"
		+ "const v: Vec2 = { x: 3.0, y: 4.0 };\nconsole.log(`${a2(v)} ${a3(v).x} ${a5(v)}`);\n");
	assert js.ok;
	if (js.ok) { assert !js.value.contains("msValCopy_"); }
}

test "a struct parameter of a routine whose callee writes a struct field through module state is copied on entry" {
	const js = compileToJS(VEC2
		+ "let g: Vec2 = { x: 1.0, y: 1.0 };\nfunction bump(): void { g.x++; }\n"
		+ "function a6(p: Vec2): float32 { bump(); return p.x; }\nconsole.log(`${a6(g)}`);\n");
	assert js.ok;
	if (js.ok) { assert js.value.contains("p = msValCopy_"); }
}

test "a struct parameter a nested closure captures is copied on entry" {
	const js = compileToJS(VEC2
		+ "function a7(p: Vec2): () => float32 { return () => sum(p.x, p.y); }\n"
		+ "const v: Vec2 = { x: 3.0, y: 4.0 };\nconsole.log(`${a7(v)()}`);\n");
	assert js.ok;
	if (js.ok) { assert js.value.contains("p = msValCopy_"); }
}
