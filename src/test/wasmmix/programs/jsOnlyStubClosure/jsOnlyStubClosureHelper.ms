when (js) {
	export extern function jsTimes(n: int32, f: (i: int32) => void): void
		from "((n, f) => { for (let i = 0; i < n; i++) f(i); })(#, #)";
}

export function helperEach(): void {
	jsTimes(2, (i: int32): void => {
		console.log(`helper ${i}`);
	});
}
