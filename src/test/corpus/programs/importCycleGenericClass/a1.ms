import { grow } from "./a2";

export class Box<T> {
	v: T;
	constructor(v: T) { this.v = v; }
	map<U>(f: (x: T) => U): Box<U> { return new Box<U>(f(this.v)); }
}

export function viaGrow(): number { return grow(); }
