let drops = 0;

export function dropped(): int32 {
	return drops;
}

export class Box<F> {
	f: F;
	constructor(f: F) { this.f = f; }
}

function onDestroy<F>(this self: Box<F>): void {
	drops += 1;
}
