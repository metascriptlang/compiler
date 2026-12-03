import { Tok } from "./tok";
import { use } from "./glue";

export function mk(n: int32): Tok<int32> {
	return { v: n };
}

export function run(n: int32): int32 {
	return use(n);
}
