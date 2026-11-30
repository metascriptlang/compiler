import { compileToC, compileToJS } from "../helpers";

function emitted(source: string): string {
	const c = compileToC(source);
	return c.ok ? c.value : "error: " + c.error;
}

test "C: an extern struct of plain fields gets no lifecycle hook" {
	const c = emitted(`extern struct W { a: int32; }
		extern function wGet(): Ptr<W>;
		struct Holder { w: W; n: int32; }
		const h: Holder = { w: { a: 4 }, n: 1 };
		console.log(wGet().a + h.w.a);`);
	assert !c.contains("WDestroy"), c;
	assert !c.contains("WCopy"), c;
}

test "C: an extern struct that holds a managed field names its hooks under the msExt_ prefix, not the bare C type" {
	const c = emitted(`extern struct M { name: string; k: int32; }
		function mk(): M { return { name: "x" + (1 + 1).toString(), k: 2 }; }
		const m = mk();
		const d = m;
		console.log(m.name, d.k);`);
	assert c.split("\n").some((line: string): boolean => line.startsWith("void msExt_MDestroy")), c;
	assert !c.split("\n").some((line: string): boolean => line.startsWith("void MDestroy")), c;
}

test "JS: an extern struct of plain fields still compiles" {
	const js = compileToJS(`extern struct W { a: int32; }
		const w: W = { a: 4 };
		console.log(w.a);`);
	assert js.ok, js.ok ? "" : js.error;
}
