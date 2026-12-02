export class Bag<V> {
	items: V[] = [];
	constructor() {}
	constructor(source: Array<V>) {
		for (const v of source) this.items.push(v);
	}
}

export class Pair<V> extends Bag<V> {
	constructor(a: V, b: V) {
		super([a, b]);
	}
}
