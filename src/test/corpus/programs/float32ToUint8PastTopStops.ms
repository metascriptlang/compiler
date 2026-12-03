// @exit: 1
// @stdout: value 256 not in range 0 .. 255
// @xfail(danger): --danger drops range checks, so the conversion is undefined in C instead of stopping
// note: a float32 converted to uint8 through a generic `as T` keeps 255.5 as 255 and stops at 256. Same on every backend.

function conv<T>(v: float32): T { return v as T; }

function main(): void {
	const top: float32 = 255.5;
	const past: float32 = 256.0;
	console.log(`kept=${conv<uint8>(top)}`);
	console.log(conv<uint8>(past));
	console.log("unreachable");
}

main();
