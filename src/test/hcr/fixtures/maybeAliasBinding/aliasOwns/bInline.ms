class Slot {
	value: number | string | null = null;
}

export function viaInline(value: number | string | null): string {
	const slot = new Slot();
	slot.value = value;
	const kept: number | string | null = slot.value;
	return `${kept}`;
}
