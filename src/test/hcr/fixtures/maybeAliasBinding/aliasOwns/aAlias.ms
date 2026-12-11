import { StyleValue } from "./values";

class Slot {
	value: StyleValue = null;
}

export function viaAlias(value: StyleValue): string {
	const slot = new Slot();
	slot.value = value;
	const kept: StyleValue = slot.value;
	return `${kept}`;
}
