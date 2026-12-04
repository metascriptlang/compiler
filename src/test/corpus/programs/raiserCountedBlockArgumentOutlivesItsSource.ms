// @stdout: 7
// @stdout: newab
// @stdout: 4
// @stdout: ngcd
// @stdout: 7
// @stdout: naab 2
// @stdout: abm0 abm0 8 9
// @stdout: abm0 abm0 0
// @stdout: ngcd abm0 ngcd
// @stdout: cdm1 cdm1 10 11
// @stdout: cdm1 cdm1 1
// @stdout: abm0 cdm1 abm0
// @stdout: abm2 abm2 12 13
// @stdout: abm2 abm2 2
// @stdout: cdm1 abm2 cdm1
// @stdout: abm2 abm2 2
// @stdout: done
// note: a struct of a string and a number passed by value stays whole while the callee replaces the place it came from (a field, a module variable, an array element), lets its string escape into a module variable or a result, and swaps it with a module variable. Same output on every lane.

struct Tag { name: string; n: int64 }
class Box {
	t: Tag;
	constructor(t: Tag) { this.t = t; }
}
const names: string[] = ["ab", "cd"];
let kept: string = "";
let globalTag: Tag = { name: "g" + names[0], n: 1 };
const box = new Box({ name: "box" + names[1], n: 2 });
const arr: Tag[] = [];

function mk(i: int64): Tag {
	const t: Tag = { name: names[i & 1] + "m" + i, n: i };
	return t;
}

function clobberBox(t: Tag): int64 {
	box.t = { name: "new" + names[0], n: 9 };
	return t.name.length + t.n;
}

function clobberGlobal(t: Tag): int64 {
	globalTag = { name: "ng" + names[1], n: 7 };
	return t.name.length + t.n;
}

function clobberArr(t: Tag): int64 {
	arr[0] = { name: "na" + names[0], n: 5 };
	arr.push({ name: "p" + names[1], n: 1 });
	return t.name.length + t.n;
}

function keep(t: Tag): void {
	kept = t.name;
}

function nameOf(t: Tag): string {
	return t.name;
}

function both(a: Tag, b: Tag): int64 {
	return a.name.length + b.name.length + a.n + b.n;
}

function swapOut(t: Tag): Tag {
	const old = globalTag;
	globalTag = t;
	return old;
}

function run(i: int64): void {
	const t = mk(i);
	keep(t);
	const s = nameOf(t);
	console.log(kept, s, both(t, t), both(mk(i + 1), t));
	const u = t;
	console.log(u.name, nameOf(u), t.n);
	const back = swapOut(u);
	console.log(back.name, globalTag.name, nameOf(back));
}

console.log(clobberBox(box.t));
console.log(box.t.name);
console.log(clobberGlobal(globalTag));
console.log(globalTag.name);
arr.push(mk(3));
console.log(clobberArr(arr[0]));
console.log(arr[0].name, arr.length);
for (let i: int64 = 0; i < 3; i += 1) run(i);
console.log(kept, globalTag.name, globalTag.n);
console.log("done");
