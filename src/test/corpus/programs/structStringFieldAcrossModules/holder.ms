export struct Tag { name: string; n: int32; }

export class Holder {
	t: Tag = { name: "init", n: 0 };
}

export function put(h: Holder, name: string, n: int32): void {
	h.t = { name, n };
}

export function show(h: Holder): string {
	return `${h.t.name} ${h.t.n}`;
}
