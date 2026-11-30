// @xfail(raiser): the Raiser VM drains destroy routines from a LIFO stack (`vm.dropped`, vmDrain in src/raiser/vm.ms), so a tuple, nested tuple or array of hooked values destroys last to first; a struct's fields already match
// @skip-js: C-only by design: user lifecycle hooks run where the DRC runs; JS has no destructors
// @stdout: local 4,5
// @stdout: nested 20,21,22,23
// @stdout: field 6,7
// @stdout: vec 8,9,10,11
// @stdout: returned 30,31
// @stdout: array 60,61,62
// @stdout: struct 71,70
// note: a tuple of hooked values destroys its elements in index order, nested tuples included, whether it is a local, a struct field, a Vec element or a returned value, as a plain array does, while a struct destroys its fields last to first; one line per case, so the order is part of the byte-compared text.
struct H { id: int32; }
let order = "";
function onDestroy(this h: H): void { order += (order == "" ? "" : ",") + h.id.toString(); }
struct Two { a: H; b: H; }
struct Holder { t: [H, H]; }
function made(): [H, H] { return [{ id: 30 }, { id: 31 }]; }
function report(name: string): void {
	console.log(name + " " + order);
	order = "";
}
function run(): void {
	{
		const t: [H, H] = [{ id: 4 }, { id: 5 }];
		console.log("in " + t[0].id.toString());
	}
	report("local");
	{
		const n: [H, [H, H], H] = [{ id: 20 }, [{ id: 21 }, { id: 22 }], { id: 23 }];
		console.log("in " + n[0].id.toString());
	}
	report("nested");
	{
		const h: Holder = { t: [{ id: 6 }, { id: 7 }] };
		console.log("in " + h.t[0].id.toString());
	}
	report("field");
	{
		const v: Vec<[H, H]> = [[{ id: 8 }, { id: 9 }], [{ id: 10 }, { id: 11 }]];
		console.log("in " + v.length.toString());
	}
	report("vec");
	{
		const r: [H, H] = made();
		console.log("in " + r[0].id.toString());
	}
	report("returned");
	{
		const a: H[] = [{ id: 60 }, { id: 61 }, { id: 62 }];
		console.log("in " + a.length.toString());
	}
	report("array");
	{
		const s: Two = { a: { id: 70 }, b: { id: 71 } };
		console.log("in " + s.a.id.toString());
	}
	report("struct");
}
run();
