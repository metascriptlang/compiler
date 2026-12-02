// @stdout: none 1 2|one 5 2|two 5 6|named 1 2|a 7 2 one|b 3 4 two|none 1 2|one 9 2|p 1 2|scaled -1 6 10|bag 1|ints 6|both 1|floats 1|t 2|u 0|crate 2 0

class Point {
	x: int32 = 1;
	y: int32 = 2;
	tag: string = "init";
	constructor() {
		this.tag = "none";
	}
	constructor(x: int32) {
		this.x = x;
		this.tag = "one";
	}
	constructor(x: int32, y: int32) {
		this.x = x;
		this.y = y;
		this.tag = "two";
	}
	constructor(tag: string) {
		this.tag = tag;
	}
	show(): string {
		return `${this.tag} ${this.x} ${this.y}`;
	}
}

class Named extends Point {
	label: string;
	constructor(label: string) {
		super(7);
		this.label = label;
	}
	constructor(label: string, x: int32, y: int32) {
		super(x, y);
		this.label = label;
	}
	describe(): string {
		return `${this.label} ${this.x} ${this.y} ${this.tag}`;
	}
}

class Plain extends Point {}

class Scaled {
	v: int32 = 0;
	constructor() {
		this.v = -1;
	}
	constructor(base: int32, factor: int32 = 3) {
		this.v = base * factor;
	}
}

class Bag<V> {
	items: V[] = [];
	constructor() {}
	constructor(source: Array<V>) {
		for (const v of source) this.items.push(v);
	}
	put(sink v: V): void {
		this.items.push(v);
	}
}

class Tagged<V> extends Bag<V> {
	tag: string;
	constructor(tag: string) {
		super();
		this.tag = tag;
	}
	constructor(tag: string, source: Array<V>) {
		super(source);
		this.tag = tag;
	}
}

class Crate<V> extends Bag<V> {}

const lines: string[] = [];

function owned(): void {
	const bag = new Bag<string>();
	bag.put("only");
	lines.push(`bag ${bag.items.length}`);
	const ints = new Bag<int32>([1, 2, 3]);
	let sum: int32 = 0;
	for (const n of ints.items) sum += n;
	lines.push(`ints ${sum}`);
	const both = new Bag<int32>();
	both.put(4);
	lines.push(`both ${both.items.length}`);
	const floats = new Bag<float64>([1.5]);
	lines.push(`floats ${floats.items.length}`);
	const tagged = new Tagged<string>("t", ["x", "y"]);
	lines.push(`${tagged.tag} ${tagged.items.length}`);
	const bare = new Tagged<int32>("u");
	lines.push(`${bare.tag} ${bare.items.length}`);
	const crate = new Crate<int32>([7, 8]);
	const hollow = new Crate<int32>();
	lines.push(`crate ${crate.items.length} ${hollow.items.length}`);
}

lines.push(new Point().show());
lines.push(new Point(5).show());
lines.push(new Point(5, 6).show());
lines.push(new Point("named").show());
lines.push(new Named("a").describe());
lines.push(new Named("b", 3, 4).describe());
lines.push(new Plain().show());
lines.push(new Plain(9).show());
lines.push(new Plain("p").show());
lines.push(`scaled ${new Scaled().v} ${new Scaled(2).v} ${new Scaled(2, 5).v}`);
owned();
console.log(lines.join("|"));
