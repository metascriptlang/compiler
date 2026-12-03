import { Box } from "./box";
import { Color as C } from "./api";

export function keep(b: Box<(a0: C) => C>): int32 {
	return b.f(C.Green) == C.Green ? 1 : 0;
}
