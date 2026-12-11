// @stdout: global 3 1,2,3 67 | field 3 1,2,3 67
const arr: int32[] = [1, 2, 3];

class Box {
	items: int32[] = [1, 2, 3];
}

const box = new Box();

function growArr(): int32 {
	for (let i = 0; i < 64; i++) arr.push(4);
	return 0;
}

function growBox(): int32 {
	for (let i = 0; i < 64; i++) box.items.push(4);
	return 0;
}

function seen(s: Readonly<Span<int32>>, n: int32): string { return `${s.length + n} ${s[0]},${s[1]},${s[2]}`; }

function viaGlobal(s: Readonly<Span<int32>>): string { return seen(s, growArr()); }
function viaField(s: Readonly<Span<int32>>): string { return seen(s, growBox()); }

const first = viaGlobal(arr);
const second = viaField(box.items);
console.log(`global ${first} ${arr.length} | field ${second} ${box.items.length}`);
