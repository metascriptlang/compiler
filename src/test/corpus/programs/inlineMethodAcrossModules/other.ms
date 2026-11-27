import { Meter, Slot } from "./lib";

export function fromOther(m: Meter, s: Slot<string>): string {
	m.add(2);
	m.reading = m.doubled + 1;
	const old = s.swap("other");
	return `${m.describe()} ${old} ${s.value}`;
}
