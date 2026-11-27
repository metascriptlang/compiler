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
