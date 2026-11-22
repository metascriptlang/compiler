// @skip-js: user lifecycle hooks run where the DRC runs; JS has no destructors
// @stdout: param: R9 R0 got4
// @stdout: local: R9 got9
// @stdout: virtual: R9 R0 got6
// @stdout: nested: R9 R0 got7
struct R { id: int32; }
struct Holder { r: R; tag: string; }

let seen: string = "";
let got: int32 = 0;

function onDestroy(this r: R): void { seen += ` R${r.id}`; }
function mk(id: int32): R { return { id: id }; }

class Source { read(): int32 { return 0; } }
class Six extends Source { override read(): int32 { return 6; } }

function viaParam(f: () => int32): void {
	const t = mk(9);
	const h: Holder = { r: t, tag: "t" };
	got = f();
}

function viaLocal(): void {
	const base = got;
	const f = (): int32 => base + 5;
	const t = mk(9);
	const h: Holder = { r: t, tag: "t" };
	got = f();
}

function viaVirtual(s: Source): void {
	const t = mk(9);
	const h: Holder = { r: t, tag: "t" };
	got = s.read();
}

function viaNested(f: () => int32): void {
	const t = mk(9);
	if (got >= 0) {
		const h: Holder = { r: t, tag: "t" };
		got = f() + 1;
	}
}

function report(name: string): void {
	console.log(`${name}:${seen} got${got}`);
	seen = "";
}

viaParam((): int32 => 4);
report("param");
viaLocal();
report("local");
const six: Source = new Six();
viaVirtual(six);
report("virtual");
viaNested((): int32 => 6);
report("nested");
