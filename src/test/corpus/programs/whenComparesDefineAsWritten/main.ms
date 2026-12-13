// Parity program — a `when` compares a define as the integer it holds: -5 is below zero and not 5,
// and 4294967296 is past int32 rather than wrapped. The level is a string because a build.ms define
// takes no negative number literal.
//
// @stdout: below equal past
// @exit: 0

let sign = "above";
when (defineSignLevel < 0) {
	sign = "below";
}
let equal = "other";
when (defineSignLevel == -5) {
	equal = "equal";
}
let width = "within";
when (defineSignBig > 2147483647) {
	width = "past";
}
console.log(`${sign} ${equal} ${width}`);
