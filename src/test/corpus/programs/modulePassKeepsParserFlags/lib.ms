export interface Shape {
	w: int32;
	h: int32;
}

export function area(s: Shape): int32 {
	return s.w * s.h;
}
