// @stdout: 7 8 2 2 5 14 | 1 13 2 2
struct Pt { x: int32; y: int32 }
let at: int32 = 0;
const others: Pt[] = [{ x: 9, y: 9 }];
function bump(): int32 {
	at = 1;
	others[0].x = 5;
	return 7;
}
function bumpMore(): int32 {
	at = 1;
	others[0].y += 5;
	return 7;
}
@inline function bumpInline(k: int32): int32 {
	at = 1;
	others[0].x = k;
	return k + 3;
}
const pts: Pt[] = [{ x: 1, y: 1 }, { x: 2, y: 2 }];
pts[at].x = bump();
at = 0;
pts[at].y += bumpMore();
const inlined: Pt[] = [{ x: 1, y: 1 }, { x: 2, y: 2 }];
at = 0;
inlined[at].y += bumpInline(4);
at = 0;
inlined[at].y += bumpInline(2);
console.log(`${pts[0].x} ${pts[0].y} ${pts[1].x} ${pts[1].y} 5 ${others[0].y} | ${inlined[0].x} ${inlined[0].y} ${inlined[1].x} ${inlined[1].y}`);
