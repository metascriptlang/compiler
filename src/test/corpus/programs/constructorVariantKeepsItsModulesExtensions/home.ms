export function tag(this s: string | number): string { return "home"; }

export class Q {
	t: string = "";
	constructor(x: number);
	constructor(x: string);
	constructor(x: number | string) { this.t = x.tag(); }
}

export class Opt {
	t: string = "";
	constructor(x: number, tail?: string);
	constructor(x: string, tail?: string);
	constructor(x: number | string, tail?: string) { this.t = x.tag() + (tail ?? "d"); }
}

export class Inl {
	t: string = "";
	constructor(x: number);
	constructor(x: string);
	@inline
	constructor(x: number | string) { this.t = x.tag(); }
}

export class Base {
	t: string = "";
	constructor(x: number);
	constructor(x: string);
	constructor(x: number | string) { this.t = x.tag(); }
}
