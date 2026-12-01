import { URL } from "./jsObjectMemberGuardsApi";

@wasm
export function bump(xs: Span<int32>, u: URL): int32 {
	xs[0] = xs[0] + 1;
	return u.href.length;
}

@wasm
export function add(ref sum: int32, u: URL): int32 {
	sum += 1;
	u.pathname = "/changed";
	return sum;
}

@wasm
export function fine(u: URL): string {
	return u.pathname;
}
