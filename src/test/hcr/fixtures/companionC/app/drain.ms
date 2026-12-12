import { hcrJobsDrain, hcrJobsBump } from "./jobs.h";

export function drained(): int32 {
	return hcrJobsDrain();
}

export function bumpFromDrain(): int32 {
	return hcrJobsBump();
}
