// @stdout: 492 53 1 30 205 207

class Point {
	x: int32 = 1;
	y: int32 = 2;
	constructor() {}
	constructor(x: int32) {
		this.x = x;
	}
	constructor(x: int32, y: int32) {
		this.x = x;
		this.y = y;
	}
}

class Deep extends Point {
	constructor(k: int32) {
		super(k, k + 1);
	}
	constructor() {
		super(40);
	}
}

class Bag<V> {
	items: V[] = [];
	constructor() {}
	constructor(source: Array<V>) {
		for (const v of source) this.items.push(v);
	}
}

function tally(n: int32): int32 {
	const bag = new Bag<int32>([n, n]);
	const none = new Bag<int32>();
	const p = new Point(n);
	return bag.items.length * 100 + none.items.length * 10 + p.x;
}

const points = @comptime {
	const p = new Point(4);
	const q = new Point(4, 9);
	const r = new Point();
	return p.x * 100 + q.y * 10 + r.y;
};
const derived = @comptime {
	const d = new Deep(5);
	const e = new Deep();
	return d.x + d.y + e.x + e.y;
};
const firstBody = @comptime {
	const bag = new Bag<int32>();
	bag.items.push(1);
	return bag.items.length;
};
const laterBody = @comptime {
	const bag = new Bag<int32>([1, 2, 3]);
	const none = new Bag<int32>();
	return bag.items.length * 10 + none.items.length;
};
const throughHelper = @comptime {
	return tally(5);
};
console.log(points, derived, firstBody, laterBody, throughHelper, tally(7));
