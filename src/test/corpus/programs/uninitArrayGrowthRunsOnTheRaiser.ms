// @stdout: 27 7 8 9
// @exit: 0
// @skip-js: the program binds a C runtime routine by name, which JS does not have

extern function growUninit<T>(this arr: T[], n: int64): void from "&msGenericArraySetLenUninit";

function grown(): int32[] {
	const xs: int32[] = [7];
	xs.growUninit(3);
	xs[1] = 8;
	xs[2] = 9;
	return xs;
}

const folded: int32 = @comptime {
	const xs = grown();
	return xs[0] + xs[1] + xs[2] + xs.length;
};

console.log(folded, grown().join(" "));
