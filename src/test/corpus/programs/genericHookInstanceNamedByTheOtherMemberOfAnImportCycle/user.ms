import { Box } from "./box";
import { k1 } from "./glue";

export const N: int32 = 1;

export function run(b: Box<int32>): int32 {
	return k1(b.f);
}
