import { Meter, Slot, Shape, Square, Bytes } from "./lib";

export function fromOther(m: Meter, s: Slot<string>): string {
	m.add(2);
	m.reading = m.doubled + 1;
	const old = s.swap("other");
	return `${m.describe()} ${old} ${s.value}`;
}

export function describeShape(shape: Shape): string {
	return `${shape.name} ${shape.area()}`;
}

export function squareDirect(sq: Square): string {
	return `${sq.name} ${sq.area()}`;
}

export function fillThroughBase(b: Bytes, value: number): string {
	return b.fill(value, 1).data.join(",");
}
