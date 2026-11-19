// @stdout: 3
// @stdout: -1
// @stdout: 0,none,2,none
// @stdout: true,none,false
// @stdout: 0.5,none,2.25
// @stdout: 9007199254740993,none,-1
// @stdout: [],none,[é✓],[x]
// @stdout: auto,none,off
// @stdout: sum 14 none 9,2,3
// @stdout: caught boom none
import {
	Mode,
	pick,
	wholes,
	flags,
	reals,
	wides,
	texts,
	modes,
	viewed,
	caught,
} from "./callbackNullableResultWasm";

console.log(`${pick((x: int32): int32 | null => x + 2)}`);
console.log(`${pick((x: int32): int32 | null => null)}`);
console.log(wholes(4, (i: int32): int32 | null => i % 2 == 0 ? i : null));
console.log(flags(3, (i: int32): boolean | null => {
	if (i == 1) return null;
	return i == 0;
}));
console.log(reals(3, (i: int32): float64 | null => {
	if (i == 1) return null;
	const low: float64 = 0.5;
	const high: float64 = 2.25;
	return i == 0 ? low : high;
}));
console.log(wides(3, (i: int32): int64 | null => {
	if (i == 1) return null;
	const big: int64 = 9007199254740993;
	const small: int64 = -1;
	return i == 0 ? big : small;
}));
console.log(texts(4, (i: int32): string | null => {
	if (i == 1) return null;
	return i == 0 ? "" : i == 2 ? "é✓" : "x";
}));
console.log(modes(3, (i: int32): Mode | null => {
	if (i == 1) return null;
	return i == 0 ? Mode.Auto : Mode.Off;
}));

let labels: int32 = 0;
console.log(viewed((xs: Span<int32>): string | null => {
	labels += 1;
	if (labels > 1) return null;
	xs[0] = 9;
	return `sum ${xs[0] + xs[1] + xs[2]}`;
}));
console.log(caught((i: int32): string | null => {
	if (i == 0) throw new Error("boom");
	return null;
}));
