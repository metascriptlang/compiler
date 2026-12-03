import { Box } from "./box";
import { k1, k2, k3 } from "./glue";

export const N: int32 = 1;

export function run(n: int32): int32 {
	return k1(new Box<int32>(n)) + k2(new Box<string>("ab")) + k3(new Box<(n: int32) => int32>((n: int32): int32 => n * 10));
}
