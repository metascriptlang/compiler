when (js) {
	extern class Meter {
		constructor(n: string) {}
		get size(): number { return 0; }
	}
	extern class Event {
		constructor(type: string) {}
		readonly type: string;
		static readonly NONE: number;
	}
}

class Mine extends Event {
	extra: int32 = 1;
}

@wasm
export function built(): string {
	const m = new Mine("x");
	return m.type;
}

@wasm
export function constant(): number {
	return Event.NONE;
}

@wasm
export function sized(): number {
	return new Meter("a").size;
}
