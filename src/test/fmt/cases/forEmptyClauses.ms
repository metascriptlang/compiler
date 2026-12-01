import { assertFmtContains, assertFmtIdempotent, assertFmtPreservesAst } from "../roundtrip";

const SOURCES = [
	["for (;;) { break; }", "for (;;) {"],
	["let i = 0;\nfor (; i < 3; i += 1) {}", "for (; i < 3; i += 1)"],
	["for (let j = 0; ; j += 1) { break; }", "for (let j = 0; ; j += 1)"],
	["for (let k = 0; k < 3; ) { k += 1; }", "for (let k = 0; k < 3; )"],
	["let m = 0;\nfor (m = 1; ; ) { break; }", "for (m = 1; ; )"],
];

test "fmt: a for loop prints each empty clause as nothing between its semicolons, stably and losslessly" {
	for (const [source, expected] of SOURCES) {
		assert assertFmtContains(source, expected), source;
		assert assertFmtPreservesAst(source), source;
		assert assertFmtIdempotent(source), source;
	}
}
