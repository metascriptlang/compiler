import { Handle } from "std/ffi";

export enum Mode { Idle, Busy, Done }

export struct Point {
	x: int32;
	y: int32;
}

export class Counter {
	n: int32 = 0;
	label: string = "c";
	mode: Mode = Mode.Idle;
	at: Point = { x: 1, y: 2 };

	bump(by: int32): int32 {
		this.n += by;
		return this.n;
	}

	named(prefix: string, m: Mode): string {
		return `${prefix}${this.label}=${this.n} ${this.mode as int32} ${m as int32}`;
	}

	move(to: Point): int32 {
		this.at = to;
		return to.x + to.y;
	}

	unused(): int32 {
		return 0;
	}

	tint(m: Mode): int32 {
		return (m as int32) + this.n;
	}

	get twice(): int32 {
		return this.n * 2;
	}

	set twice(v: int32) {
		this.n = v / 2;
	}
}

export class Base {
	tag: int32 = 7;

	shade(by: int32): int32 {
		return this.tag + by;
	}

	who(): string {
		return "base";
	}
}

export class Derived extends Base {
	extra: int32 = 1;

	override who(): string {
		return "derived";
	}
}

export class Gauge {
	level: float64 = 1.5;
}

@wasm
export function open(start: int32): Handle<Counter> {
	const c = new Counter();
	c.n = start;
	return Handle.retain(c);
}

@wasm
export function make(start: int32): Handle<Counter> {
	const c = new Counter();
	c.n = start;
	return Handle.retain(c);
}

@wasm
export function gauge(): Handle<Gauge> {
	return Handle.retain(new Gauge());
}

@wasm
export function read(h: Handle<Counter>): int32 {
	return h.value().n;
}

@wasm
export function derived(): Handle<Derived> {
	return Handle.retain(new Derived());
}
