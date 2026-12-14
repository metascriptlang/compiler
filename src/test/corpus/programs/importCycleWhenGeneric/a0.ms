import { isPlainData } from "std/typetraits";
import { other } from "./a2";

export function pick<U>(x: U): number {
	when (isPlainData<U>()) { return 1; } else { return 2; }
}

export function run(): number { return other(); }
