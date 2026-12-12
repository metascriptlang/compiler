import { createSignal, labelled } from "./signal";
import { widthNow, laterLabel } from "./later";

export function area(): number {
	const [height, setHeight] = createSignal<number>(2);
	setHeight(height() * 2);
	return widthNow() * height();
}

export function userLabel(): string {
	const [label, value] = labelled<number>("user", 3);
	return `${label}${value()} ${laterLabel()}`;
}
