class Pick {
	static of<T>(x: T[]): string { return `list ${x.length}`; }
	static of<T extends object>(x: T, n: int32): string { return `one ${n}`; }
	static last<T>(x: T): T { return x; }
	static last<T>(x: T, y: T): T { return y; }
}

console.log(Pick.of([1, 2]), Pick.of(new Pick(), 4));
console.log(Pick.last(3), Pick.last("a", "b"));
