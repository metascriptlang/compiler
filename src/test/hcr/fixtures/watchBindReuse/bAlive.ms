import { fromA } from "./a";

export function fromB(): number {
	return fromA(5) + Math.cbrt(27);
}
