import { hcrPumpLevel } from "./pump.h";
import { hcrJobsBump } from "./jobs.h";

export function level(): int32 {
	return hcrPumpLevel();
}

export function bumpFromPump(): int32 {
	return hcrJobsBump();
}
