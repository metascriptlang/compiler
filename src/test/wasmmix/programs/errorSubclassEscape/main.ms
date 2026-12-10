// @stdout: 3
// @stdout: true false empty ParseError 7 input
// @stdout: true true fatal é✓ FatalParseError 9 bang 2.5 retry 5000000000 true
// @stdout: true true  FatalParseError 1  0.25 null -3 false
// @stdout: false false plain Error
import { parse, ParseError, FatalParseError } from "./errorSubclassEscapeWasm";

function show(s: string): void {
	try {
		console.log(`${parse(s)}`);
	} catch (e) {
		const base = e instanceof ParseError;
		const fatal = e instanceof FatalParseError;
		const msg = (e as Error).message;
		const name = (e as Error).name;
		if (fatal) {
			const f = e as FatalParseError;
			console.log(`${base} ${fatal} ${msg} ${name} ${f.code} ${f.where} ${f.ratio} ${f.hint} ${f.big} ${f.flag}`);
		} else if (base) {
			const p = e as ParseError;
			console.log(`${base} ${fatal} ${msg} ${name} ${p.code} ${p.where}`);
		} else {
			console.log(`${base} ${fatal} ${msg} ${name}`);
		}
	}
}

show("abc");
show("");
show("!");
show("?");
show("x");
