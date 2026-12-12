import { createSignal, labelled } from "./signal";

const [width, setWidth] = createSignal<number>(3);
const [name, size] = labelled<number>("later", 2);

export function widthNow(): number { return width(); }
export function grow(by: number): void { setWidth(width() + by); }
export function laterLabel(): string { return `${name}${size()}`; }
