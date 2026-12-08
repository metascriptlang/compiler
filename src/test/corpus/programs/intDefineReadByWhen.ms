// Parity program — a `when` reads an @intDefine const declared above it as the const's value, at module level and in a
// function body below it: with no define of its name that is the initializer.
//
// @stdout: top4 range lt6 body4
// @exit: 0

@intDefine const intDefineSeen: int32 = 4;
let seen: string[] = [];
when (intDefineSeen == 4) {
	seen.push("top4");
} else {
	seen.push("top-other");
}
when (intDefineSeen > 3 && intDefineSeen < 5) {
	seen.push("range");
}
function body(): void {
	when (intDefineSeen == 4) {
		seen.push("body4");
	} else {
		seen.push("body-other");
	}
}
when (intDefineSeen >= 6) {
	seen.push("ge6");
} else {
	seen.push("lt6");
}
body();
console.log(seen.join(" "));
