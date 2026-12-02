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

test "C: a pointer to an extern struct with a plain function pointer field is classified without a hook" {
	const c = emitted(`type DropFn = CFunction<(p: Ptr<void> | null) => void>;
		extern struct S { drop: DropFn | null; n: int64; }
		extern function make(): Ptr<S>;
		function drop(p: Ptr<void> | null): void {}
		function f(): Ptr<S> {
			const r = make();
			r.drop = (drop as Ptr<void>) as DropFn;
			return r;
		}
		console.log(f);`);
	assert !c.startsWith("error"), c;
}

test "C: a nullable cstring field is a raw C pointer, so a hook of its struct counts nothing on it" {
	const c = emitted(`extern struct T { name: cstring | null; s: string; }
		extern function getT(): Ptr<T>;
		function shown(t: Ptr<T> | null): string { return t == null || t.name == null ? "n" : t.s; }
		console.log(shown(getT()));`);
	const lines = c.split("\n");
	assert lines.some((line: string): boolean => line.startsWith("void msExt_TCopy")), c;
	assert !lines.some((line: string): boolean => (line.includes("Incref(") || line.includes("Decref(") || line.includes("msPtrWasMoved(")) && line.includes(".name)")), c;
}
