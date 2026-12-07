// @skip-js: JS has no destructors; a user lifecycle hook runs where the DRC runs
// @stdout: using a
// @stdout: destroy a
// @stdout: after use
// @stdout: loop 0
// @stdout: destroy l0
// @stdout: loop 1
// @stdout: destroy l1
// @stdout: holder made
// @stdout: destroy held
// @stdout: holder gone
// note: a class's onDestroy runs when its last owner's scope ends: a local, a local of each loop iteration, and an object held only by a field of a dropped holder (inbox 2026-10-21-raiser-never-runs-a-class-ondestroy)
class Res {
	name: string;
	constructor(name: string) { this.name = name; }
	onDestroy(): void { console.log("destroy " + this.name); }
}

class Holder {
	res: Res;
	constructor(res: Res) { this.res = res; }
}

function use(): void {
	const r = new Res("a");
	console.log("using " + r.name);
}

function loop(): void {
	for (let i: int32 = 0; i < 2; i++) {
		const r = new Res("l" + i);
		console.log("loop " + i);
	}
}

function hold(): void {
	const h = new Holder(new Res("held"));
	console.log("holder made");
}

use();
console.log("after use");
loop();
hold();
console.log("holder gone");
