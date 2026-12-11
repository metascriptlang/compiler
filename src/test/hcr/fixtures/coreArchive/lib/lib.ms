import { hcrClBump, hcrClWidth } from "./cl.h";
@link("./libcl.a");

export function bumpFromCore(): int32 {
	return hcrClBump();
}

export function widthOf<T>(item: T, size: (item: T) => int32): int32 {
	return hcrClWidth(size(item));
}
