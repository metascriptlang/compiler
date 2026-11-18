when (js) {
	export extern function jsClamp(x: int32, low: int32, high: int32): int32
		from "Math.min(Math.max(#, #), #)";
}
