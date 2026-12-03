import { mk } from "./user";

export function use(n: int32): int32 {
	const t = mk(n);
	return t.v + 1;
}
