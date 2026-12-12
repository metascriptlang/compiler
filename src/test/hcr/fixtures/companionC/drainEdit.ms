import { hcrJobsDrain, hcrJobsBump } from "./jobs.h";

export function drained(): int32 {
	return hcrJobsDrain() + 10;
}

export function bumpFromDrain(): int32 {
	return hcrJobsBump();
}
