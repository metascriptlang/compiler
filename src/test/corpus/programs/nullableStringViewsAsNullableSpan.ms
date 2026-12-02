// @stdout: text 2 -1 | plain 2
// @xfail(raiser): the Raiser reads a string held in a nullable Span<char> as an array and stops with "expected an array, got value kind String", a non-null string included; a bare Span<char> parameter reads it

function textSize(view: Readonly<Span<char>> | null): int32 {
	return view === null ? -1 : view.length as int32;
}

function viaText(s: string | null): int32 {
	return textSize(s);
}

console.log(`text ${viaText("ab")} ${viaText(null)} | plain ${textSize("ab")}`);
