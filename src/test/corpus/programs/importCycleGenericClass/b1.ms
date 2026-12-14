import { grow } from "./b2";

export class Cell<T> {
	v: T;
	constructor(v: T) { this.v = v; }
	map<U>(f: (x: T) => U): Cell<U> { return new Cell<U>(f(this.v)); }
}

export function viaGrow(): number { return grow(); }
