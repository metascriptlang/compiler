export class Tag {
	id: int32 = 0;
}

export class TaggedError extends Error {
	tag: Tag;
	constructor(m: string, tag: Tag) {
		super(m);
		this.tag = tag;
	}
}

export class HiddenError extends Error {
	private secret: int32 = 3;
	constructor(m: string) {
		super(m);
	}
	reveal(): int32 {
		return this.secret;
	}
}

export class HookedError extends Error {
	count: int32 = 0;
	constructor(m: string) {
		super(m);
	}
}

export function onDestroy(this e: HookedError): void {
	e.count = 0;
}

@wasm
export function size(s: string): int32 {
	return s.length;
}
