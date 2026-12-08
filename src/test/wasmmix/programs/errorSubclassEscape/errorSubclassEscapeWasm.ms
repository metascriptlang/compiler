export class ParseError extends Error {
	code: int32;
	where: string;
	constructor(m: string, c: int32, where: string) {
		super(m);
		this.code = c;
		this.where = where;
		this.name = "ParseError";
	}
}

export class FatalParseError extends ParseError {
	ratio: float64;
	hint: string | null;
	big: int64;
	flag: boolean;
	constructor(m: string, c: int32, where: string, ratio: float64, hint: string | null, big: int64, flag: boolean) {
		super(m, c, where);
		this.ratio = ratio;
		this.hint = hint;
		this.big = big;
		this.flag = flag;
		this.name = "FatalParseError";
	}
}

@wasm
export function parse(s: string): int32 {
	if (s == "") throw new ParseError("empty", 7, "input");
	if (s == "!") throw new FatalParseError("fatal é✓", 9, "bang", 2.5, "retry", 5000000000, true);
	if (s == "?") throw new FatalParseError("", 1, "", 0.25, null, -3, false);
	if (s == "x") throw new Error("plain");
	return s.length;
}
