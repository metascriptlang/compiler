export type Accessor<T> = () => T;
export type Setter<T> = (v: T) => void;
class Cell<T> { value: T; constructor(v: T) { this.value = v; } }

export function createSignal<T>(initial: T): [Accessor<T>, Setter<T>] {
	const cell = new Cell<T>(initial);
	return [(): T => cell.value, (v: T): void => { cell.value = v; }];
}

export function labelled<T>(label: string, initial: T): [string, Accessor<T>] {
	const cell = new Cell<T>(initial);
	return [label, (): T => cell.value];
}
