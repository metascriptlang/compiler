let steps: int32 = 0;

function scale(n: int32): int32 {
	return n * 100;
}

@inline
export function step(n: int32): int32 {
	steps += 1;
	return scale(n) + steps;
}

export class Meter {
	n: int32 = 0;

	@inline
	bump(k: int32): int32 {
		this.n += k;
		return scale(this.n);
	}
}
