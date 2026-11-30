@compile("./kept.c");

import { hcrKeptNow } from "./kept.h";

export function keptNow(): int32 {
	return hcrKeptNow();
}
