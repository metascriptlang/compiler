// @stdout: three 106 | two 106 | noEnv 6 | loop 213 | reaches 206
const lines: string[] = [];

function threeDeep(k: int32): int32 {
	const add = (x: int32): int32 => x + k;
	return add(((a: int32): int32 => ((b: int32): int32 => ((c: int32): int32 => b + c)(1))(a))(5));
}
lines.push("three " + String(threeDeep(100)));

function twoDeep(k: int32): int32 {
	const add = (x: int32): int32 => x + k;
	return add(((b: int32): int32 => ((c: int32): int32 => b + c)(1))(5));
}
lines.push("two " + String(twoDeep(100)));

function noEnv(): int32 {
	return ((a: int32): int32 => ((b: int32): int32 => ((c: int32): int32 => b + c)(1))(a))(5);
}
lines.push("noEnv " + String(noEnv()));

function inLoop(k: int32): int32 {
	let sum: int32 = 0;
	for (let i: int32 = 0; i < 2; i += 1) {
		const add = (x: int32): int32 => x + i + k;
		sum += add(((a: int32): int32 => ((b: int32): int32 => ((c: int32): int32 => b + c)(1))(a))(5));
	}
	return sum;
}
lines.push("loop " + String(inLoop(100)));

function reachesOut(k: int32): int32 {
	const add = (x: int32): int32 => x + k;
	return add(((a: int32): int32 => ((b: int32): int32 => ((c: int32): int32 => b + c + k)(1))(a))(5));
}
lines.push("reaches " + String(reachesOut(100)));

console.log(lines.join(" | "));
