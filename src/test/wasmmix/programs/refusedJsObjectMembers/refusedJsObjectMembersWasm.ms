when (js) {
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
