@compile("./kept.c");

import { hcrKeptNow } from "./decl.h";

export function keptNow(): int32 {
	return hcrKeptNow();
}
