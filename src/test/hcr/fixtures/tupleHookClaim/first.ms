import { createSignal, labelled } from "./signal";

export function firstCount(n: number): number {
	const [count, setCount] = createSignal<number>(0);
	setCount(count() + n);
	return count();
}

export function firstLabel(): string {
	const [label, value] = labelled<number>("first", 1);
	return `${label}${value()}`;
}
