import { Box } from "./box";
import { k1 } from "./glue";

export const N: int32 = 1;

export function run(n: int32): int32 {
	return k1(new Box<int32>(n));
}
