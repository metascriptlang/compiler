// @stdout: base:1|mid:1|mid:2|base:3
// note: an extension on a generic base and one on its derived instance both fit a receiver that derives from them; the formal nearest the receiver wins, through one and two levels of `extends`.
struct Mid<T> extends Iterator<T> {
	tag: string;
}

struct Leaf<T> extends Mid<T> {
	extra: int32;
}

struct Side<T> extends Iterator<T> {
	tag: string;
}

function which<T>(this it: Iterator<T>): string {
	return "base:" + it.next().value;
}

function which<T>(this it: Mid<T>): string {
	return "mid:" + it.next().value;
}

const side: Side<int32> = { next: () => ({ done: false, value: 1 }), tag: "s" };
const mid: Mid<int32> = { next: () => ({ done: false, value: 1 }), tag: "m" };
const leaf: Leaf<int32> = { next: () => ({ done: false, value: 2 }), tag: "l", extra: 0 };
const third: Side<int32> = { next: () => ({ done: false, value: 3 }), tag: "t" };

console.log(`${side.which()}|${mid.which()}|${leaf.which()}|${third.which()}`);
