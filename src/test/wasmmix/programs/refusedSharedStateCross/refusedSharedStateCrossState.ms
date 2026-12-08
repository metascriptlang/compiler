let count: int32 = 0;

export class C {
	constructor() {
		count += 1;
	}
}

export function read(): int32 {
	return count;
}
