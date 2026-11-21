const base: int32 = 1;

export const pick = (x: int32 = base): int32 => x;

export function back(s: float64 = 1.5): (t: float64) => float64 {
	return (t: float64): float64 => t * s;
}
