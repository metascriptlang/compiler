export class Box<T> {
	v: T;
	constructor(v: T) { this.v = v; }
	map<U>(f: (x: T) => U): U { return f(this.v); }
}
