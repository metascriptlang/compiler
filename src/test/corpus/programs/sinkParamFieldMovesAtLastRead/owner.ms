export class Box {
	n: int32 = 0;
}
export struct Big { b: Box; s: string; a: int64; c: int64; d: int64; e: int64 }

export const hole: Box[] = [];
export const bigs: Big[] = [];

export function take(sink x: Box): void { hole.push(x); }
export function bigOwned(sink h: Big): void { take(h.b); }
export function bigInferred(h: Big): void {
	bigs.push(h);
	take(h.b);
}
