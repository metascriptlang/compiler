// @stdout: 21|21|23|107|13|6|7|8|46
function apply(first: int32, make: (v: int32) => int32): int32 {
	return make(first);
}

class One {
	n: int32 = 0;
	constructor(first: int32, make: (v: int32) => int32) {
		this.n = make(first);
	}
}

class Gen<T> {
	n: T;
	constructor(first: T, make: (v: T) => T) {
		this.n = make(first);
	}
}

class Base {
	n: int32 = 0;
	constructor(first: int32, make: (v: int32) => int32) {
		this.n = make(first);
	}
}

class Derived extends Base {
	constructor(first: int32, make: (v: int32) => int32) {
		super(first, make);
	}
}

class Keeper {
	make: (v: int32) => int32;
	constructor(make: (v: int32) => int32) {
		this.make = make;
	}
}

class Two {
	n: int32 = 0;
	constructor(a: (v: int32) => int32, b: (v: int32) => int32) {
		this.n = a(1) + b(2);
	}
}

function capturing(): int32 {
	let k = 100;
	const d = new Derived(5, (v: int32): int32 => v + k + 2);
	return d.n;
}
function kept(): int32 {
	let k = 10;
	const keeper = new Keeper((v: int32): int32 => v + k);
	k = 11;
	return keeper.make(2);
}
function inLoop(): int32 {
	let total = 0;
	for (let i = 0; i < 3; i += 1) {
		const t = new One(i, (v: int32): int32 => v + i);
		total += t.n;
	}
	return total + 1;
}

const out: string[] = [];
out.push(`${apply(20, (v: int32): int32 => v + 1)}`);
const o = new One(20, (v: int32): int32 => v + 1);
out.push(`${o.n}`);

const g = new Gen<int32>(20, (v: int32): int32 => v + 3);
out.push(`${g.n}`);

out.push(`${capturing()}`);

out.push(`${kept()}`);

const two = new Two((v: int32): int32 => v + 1, (v: int32): int32 => v * 2);
out.push(`${two.n}`);

out.push(`${inLoop()}`);
out.push(`${new One(7, (v: int32): int32 => v + 1).n}`);
out.push(`${new Two((v: int32): int32 => v + 20, (v: int32): int32 => v + 20).n + 3}`);
console.log(out.join("|"));
