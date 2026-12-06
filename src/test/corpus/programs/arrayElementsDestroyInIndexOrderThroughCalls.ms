// @skip-js: C-only by design: user lifecycle hooks run where the DRC runs; JS has no destructors
// @stdout: pairs 100,101,102,103
// @stdout: twice 110,111,112
// @stdout: named a,b,c
// @stdout: vecOfArrays 130,131,132,133
// note: an array's elements destroy in index order whatever the element is (a tuple, a struct with a string beside the hook) and however the array reached its owner (through two calls, inside a Vec); one line per case, so the order is part of the byte-compared text.
struct H { id: int32; }
struct Named { tag: string; }
let order = "";
function onDestroy(this h: H): void { order += (order == "" ? "" : ",") + h.id.toString(); }
function onDestroy(this n: Named): void { order += (order == "" ? "" : ",") + n.tag; }
function inner(): H[] { return [{ id: 110 }, { id: 111 }, { id: 112 }]; }
function outer(): H[] { return inner(); }
function report(name: string): void {
	console.log(name + " " + order);
	order = "";
}
function run(): void {
	{
		const p: [H, H][] = [[{ id: 100 }, { id: 101 }], [{ id: 102 }, { id: 103 }]];
		console.log("in " + p.length.toString());
	}
	report("pairs");
	{
		const a: H[] = outer();
		console.log("in " + a.length.toString());
	}
	report("twice");
	{
		const n: Named[] = [{ tag: "a" }, { tag: "b" }, { tag: "c" }];
		console.log("in " + n.length.toString());
	}
	report("named");
	{
		const v: Vec<H[]> = [[{ id: 130 }, { id: 131 }], [{ id: 132 }, { id: 133 }]];
		console.log("in " + v.length.toString());
	}
	report("vecOfArrays");
}
run();
