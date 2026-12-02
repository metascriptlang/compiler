interface Attrs {
	id: string;
	tabindex: never;
	title?: never;
	size: int32;
}

class Holder {
	label: string;
	blocked: never;
	spare?: never;
	count: int32;
	constructor(label: string, count: int32) {
		this.label = label;
		this.count = count;
	}
}

type Shape = { name: string; banned: never; extra?: never; width: int32 };

function describe(a: Attrs): string {
	return `${a.id}:${a.size}`;
}

const attrs: Attrs = { id: "a1", size: 7 } as Attrs;
console.log(describe(attrs));
const h = new Holder("h", 3);
console.log(`${h.label}:${h.count}`);
const s: Shape = { name: "s", width: 5 } as Shape;
console.log(`${s.name}:${s.width}`);
