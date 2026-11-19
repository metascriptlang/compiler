export class GBox<T> {
	n: number;

	constructor(n: number) {
		this.n = n;
	}

	twice(): number {
		return this.n * 2;
	}
}

export function boxOf(n: number): GBox<int32> {
	return new GBox<int32>(n);
}

export class Pair<A, B> {
	left: GBox<A>;
	right: GBox<B>;

	constructor(n: number) {
		this.left = new GBox<A>(n);
		this.right = new GBox<B>(n + 1);
	}

	sum(): number {
		return this.left.twice() + this.right.twice();
	}
}
