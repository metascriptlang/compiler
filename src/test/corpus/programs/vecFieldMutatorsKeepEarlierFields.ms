// @stdout: float64 scene-alpha 7 sort -5 10 6
// @stdout: float64 scene-alpha 7 reverse 10 -5 6
// @stdout: float64 scene-alpha 7 fill 3 3 6
// @stdout: number scene-beta 7 sort -5 10 6
// @stdout: number scene-beta 7 reverse 10 -5 6
// @stdout: number scene-beta 7 fill 3 3 6
// @stdout: int32 scene-gamma 7 sort -5 10 6
// @stdout: int32 scene-gamma 7 descending 10 -5 6
// @stdout: int32 scene-gamma 7 reverse -5 10 6
// @stdout: int32 scene-gamma 7 fill 3 3 6
// note: sort, reverse and fill on a Vec field that sits inline in a class after a string and an int32 field reorder only that Vec; the earlier fields keep their values after every call.

class Floats {
	name: string;
	count: int32;
	slots: Vec<float64>;
	constructor() { this.name = "scene-alpha"; this.count = 7; this.slots = []; }
}

class Numbers {
	name: string;
	count: int32;
	slots: Vec<number>;
	constructor() { this.name = "scene-beta"; this.count = 7; this.slots = []; }
}

class Ints {
	name: string;
	count: int32;
	ids: Vec<int32>;
	constructor() { this.name = "scene-gamma"; this.count = 7; this.ids = []; }
}

const f = new Floats();
const n = new Numbers();
const k = new Ints();
for (let i: int32 = 0; i < 6; i++) {
	f.slots.push((10 - i * 3) as float64);
	n.slots.push((10 - i * 3) as number);
	k.ids.push(10 - i * 3);
}

f.slots.sort();
console.log(`float64 ${f.name} ${f.count} sort ${f.slots[0]} ${f.slots[5]} ${f.slots.length}`);
f.slots.reverse();
console.log(`float64 ${f.name} ${f.count} reverse ${f.slots[0]} ${f.slots[5]} ${f.slots.length}`);
f.slots.fill(3);
console.log(`float64 ${f.name} ${f.count} fill ${f.slots[0]} ${f.slots[5]} ${f.slots.length}`);

n.slots.sort();
console.log(`number ${n.name} ${n.count} sort ${n.slots[0]} ${n.slots[5]} ${n.slots.length}`);
n.slots.reverse();
console.log(`number ${n.name} ${n.count} reverse ${n.slots[0]} ${n.slots[5]} ${n.slots.length}`);
n.slots.fill(3);
console.log(`number ${n.name} ${n.count} fill ${n.slots[0]} ${n.slots[5]} ${n.slots.length}`);

k.ids.sort((a: int32, b: int32) => a - b);
console.log(`int32 ${k.name} ${k.count} sort ${k.ids[0]} ${k.ids[5]} ${k.ids.length}`);
k.ids.sort((a: int32, b: int32) => b - a);
console.log(`int32 ${k.name} ${k.count} descending ${k.ids[0]} ${k.ids[5]} ${k.ids.length}`);
k.ids.reverse();
console.log(`int32 ${k.name} ${k.count} reverse ${k.ids[0]} ${k.ids[5]} ${k.ids.length}`);
k.ids.fill(3);
console.log(`int32 ${k.name} ${k.count} fill ${k.ids[0]} ${k.ids[5]} ${k.ids.length}`);
