// @stdout: anon/4/A0/...|stop/4/A1/...|x/4/A1,A1+/...|y/6/A2/...|bird/2/A2,B0/tweet2|b/4/A1,A1+,B1/tweet2|anon/4/A0,B2/tweet7|anon/4/A0,B2,C0/tweet2|chick/4/A1,A1+,B1,C1/tweet2|anon/4/A0,B2,C0/tweet4|chick/4/A1,A1+,B1,C1/tweet2|true true tweet10|-1 0 6|2 made h n+ []|21 4|3 6 5 12|7 none 0 named

class Animal {
	name: string = "anon";
	legs: int32 = 4;
	trail: string[] = [];
	constructor() {
		this.trail.push("A0");
	}
	constructor(name: string) {
		this.name = name;
		this.trail.push("A1");
		if (name == "stop") return;
		this.trail.push("A1+");
	}
	constructor(name: string, legs: int32) {
		this.name = name;
		this.legs = legs;
		this.trail.push("A2");
	}
	speak(): string {
		return "...";
	}
	show(): string {
		return `${this.name}/${this.legs}/${this.trail.join(",")}/${this.speak()}`;
	}
}

class Bird extends Animal {
	wings: int32 = 2;
	constructor() {
		super("bird", 2);
		this.trail.push("B0");
	}
	constructor(name: string) {
		super(name);
		this.trail.push("B1");
	}
	constructor(wings: int32) {
		super();
		this.wings = wings;
		this.trail.push("B2");
	}
	speak(): string {
		return `tweet${this.wings}`;
	}
}

class Chick extends Bird {
	constructor(n: int32) {
		super(n + 1);
		this.trail.push("C0");
	}
	constructor() {
		super("chick");
		this.trail.push("C1");
	}
}

class Egg extends Chick {}

class Rest {
	n: int32 = 0;
	constructor(tag: string) {
		this.n = -1;
	}
	constructor(...xs: int32[]) {
		for (const x of xs) this.n += x;
	}
}

class Holder<V> {
	held: V[] = [];
	note: string = "h";
	constructor() {}
	constructor(first: V, twice: boolean) {
		this.held.push(first);
		if (twice) this.held.push(first);
		this.note = "made";
	}
	constructor(note: string) {
		this.note = note;
		if (note == "") return;
		this.note = note + "+";
	}
}

class Keeper {
	keep: (v: int32) => int32;
	n: int32 = 0;
	constructor() {
		this.keep = (v: int32): int32 => v;
	}
	constructor(first: int32, make: (v: int32) => int32) {
		this.keep = make;
		this.n = first;
	}
}

class Dollar {
	v: int32 = 0;
	constructor($args: int32) {
		this.v = $args;
	}
	constructor($args: string, k: int32) {
		this.v = ($args.length as int32) + k;
	}
}

class Local {
	v: int32 = 0;
	constructor() {
		const $args = 5;
		this.v = $args;
	}
	constructor(k: int32) {
		const $args = k * 2;
		this.v = $args;
	}
}

class Acct {
	label: string = "none";
	constructor(public id: int32) {}
	constructor(label: string) {
		this.label = label;
	}
}

const lines: string[] = [];
lines.push(new Animal().show());
lines.push(new Animal("stop").show());
lines.push(new Animal("x").show());
lines.push(new Animal("y", 6).show());
lines.push(new Bird().show());
lines.push(new Bird("b").show());
lines.push(new Bird(7).show());
lines.push(new Chick(1).show());
lines.push(new Chick().show());
lines.push(new Egg(3).show());
lines.push(new Egg().show());
const asAnimal: Animal = new Egg(9);
lines.push(`${asAnimal instanceof Chick} ${asAnimal instanceof Bird} ${asAnimal.speak()}`);
lines.push(`${new Rest("t").n} ${new Rest().n} ${new Rest(1, 2, 3).n}`);
const h = new Holder<int32>(20, true);
lines.push(`${h.held.length} ${h.note} ${new Holder<int32>().note} ${new Holder<int32>("n").note} [${new Holder<string>("").note}]`);
const kept = new Keeper(20, (v: int32): int32 => v + 1);
lines.push(`${kept.keep(kept.n)} ${new Keeper().keep(4)}`);
lines.push(`${new Dollar(3).v} ${new Dollar("ab", 4).v} ${new Local().v} ${new Local(6).v}`);
const a = new Acct(7);
const n = new Acct("named");
lines.push(`${a.id} ${a.label} ${n.id} ${n.label}`);
console.log(lines.join("|"));
