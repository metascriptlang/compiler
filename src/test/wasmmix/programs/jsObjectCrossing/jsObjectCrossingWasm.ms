import { Handle } from "std/ffi";
import { Bag, jsBag, jsHit, jsLabel, jsTick } from "./jsObjectCrossingApi";

let kept: Bag | null = null;
let heard: (b: Bag) => void = (b: Bag): void => {};

export class Shelf {
	top: Bag | null = null;
	count: int32 = 0;

	put(b: Bag): Bag | null {
		const before = this.top;
		this.top = b;
		this.count += 1;
		return before;
	}
}

@wasm
export function shelf(): Handle<Shelf> {
	return Handle.retain(new Shelf());
}

@wasm
export function touch(b: Bag): Bag {
	jsHit(b);
	return b;
}

@wasm
export function fresh(label: string): Bag {
	return jsBag(label);
}

@wasm
export function pick(a: Bag | null, b: Bag, first: boolean): Bag | null {
	return first ? a : b;
}

@wasm
export function remember(b: Bag): void {
	kept = b;
}

@wasm
export function recall(): Bag | null {
	return kept;
}

@wasm
export function forget(): void {
	kept = null;
}

@wasm
export function passed(b: Bag): int32 {
	return 1;
}

@wasm
export function refused(b: Bag): int32 {
	throw new Error(`no ${jsLabel(b)}`);
}

@wasm
export function visit(n: int32, see: (b: Bag) => int32): int32 {
	let total = 0;
	for (let i = 0; i < n; i += 1) total += see(jsBag(`v${i}`));
	return total;
}

@wasm
export function built(make: (label: string) => Bag): string {
	const bag = make("made");
	jsHit(bag);
	return `${jsLabel(bag)} ${jsHit(bag)}`;
}

@wasm
export function relayed(
	b: Bag | null,
	through: (b: Bag | null) => Bag | null,
): boolean {
	return through(b) == b;
}

@wasm
export function listen(hear: (b: Bag) => void): void {
	heard = hear;
}

@wasm
export function fire(b: Bag): void {
	heard(b);
}

@wasm
export function unlisten(): void {
	heard = (b: Bag): void => {};
}

@wasm
export async function hitLater(b: Bag): Promise<Bag> {
	await jsTick();
	jsHit(b);
	return b;
}

@wasm
export async function madeLater(label: string): Promise<Bag | null> {
	await jsTick();
	return label == "" ? null : jsBag(label);
}
