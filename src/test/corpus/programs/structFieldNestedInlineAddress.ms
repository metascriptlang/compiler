// @skip-js: a Ptr<void> compares byte addresses, which a JS value does not have
// @stdout: true false
// note: a nested scalar struct laid first in a class cell has the class's own address as a Ptr<void>, as C has it, and a part past it does not
struct Pt { x: int32; y: int32; }
struct Pair { a: Pt; b: Pt; }
class G { pr: Pair = { a: { x: 0, y: 0 }, b: { x: 0, y: 0 } }; tail: int64 = 0; }

function main(): void {
	const g = new G();
	console.log((g as Ptr<void>) == (g.pr as Ptr<void>), (g as Ptr<void>) == (g.pr.b as Ptr<void>));
}
main();
