export actor Counter {
	n: int32 = 0;
	bump(): void {
		this.n = this.n + 1;
	}
	get(): int32 {
		return this.n;
	}
}
