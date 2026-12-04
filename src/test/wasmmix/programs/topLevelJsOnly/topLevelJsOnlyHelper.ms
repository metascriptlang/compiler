when (js) {
	extern function jsHelperLabel(n: int32): string from "('helper ' + #)";
}

console.log(jsHelperLabel(3));

export function factor(): int32 {
	return 2;
}
