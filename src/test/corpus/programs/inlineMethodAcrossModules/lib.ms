export class Meter {
	count: number = 0;
	label: string;

	constructor(label: string) {
		this.label = label;
	}

	@inline
	add(n: number): number {
		if (!(n >= 0)) throw new RangeError(`negative step: ${n}`);
		this.count += n;
		return this.count;
	}

	@inline
	get doubled(): number {
		return this.count * 2;
	}

	@inline
	set reading(v: number) {
		this.count = v;
	}

	@noinline
	describe(): string {
		return `${this.label}=${this.count}`;
	}
}

export class Slot<T> {
	held: T;

	constructor(held: T) {
		this.held = held;
	}

	@inline
	swap(next: T): T {
		const prev = this.held;
		this.held = next;
		return prev;
	}

	@inline
	get value(): T {
		return this.held;
	}
}

export class Shape {
	side: number = 2;

	@inline
	area(): number {
		return this.side * this.side;
	}

	@inline
	get name(): string {
		return "shape";
	}
}

export class Square extends Shape {
	@inline
	area(): number {
		return super.area() + 1;
	}

	@inline
	get name(): string {
		return "square";
	}
}

export class Tile extends Square {
	get name(): string {
		return "tile";
	}
}

export class Bytes {
	data: number[] = [0, 0, 0, 0, 0];

	get length(): number {
		return this.data.length;
	}

	@inline
	fill(value: number, begin: number = 0, end: number = this.length): Bytes {
		for (let i = begin; i < end; i++) this.data[i] = value;
		return this;
	}
}

export class CheckedBytes extends Bytes {
	fill(value: number, begin: number = 0, end: number = this.length): Bytes {
		if (!(begin >= 0 && end <= this.length)) throw new RangeError(`out of range: ${begin}..${end}`);
		return super.fill(value + 10, begin, end);
	}
}
