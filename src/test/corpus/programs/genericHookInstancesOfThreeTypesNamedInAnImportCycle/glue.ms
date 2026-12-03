import { Box } from "./box";
import { N } from "./user";

export function k1(b: Box<int32>): int32 {
	return b.f + N;
}

export function k2(b: Box<string>): int32 {
	return b.f.length + N;
}

export function k3(b: Box<(n: int32) => int32>): int32 {
	return b.f(2) + N;
}
