import { strictErrorCount, hasError } from "./helpers";

const pre = "class Counter { n: int32 = 0; bump(): int32 { this.n += 1; return this.n; } }\n";

test "a cast of a method read as a value names the method" {
	const src = pre + "function t(c: Counter): void { const x = c.bump as int32; }";
	assert strictErrorCount(src) == 1;
	assert hasError(src, "'c.bump' is a function, not a int32; call it (c.bump()) to use its result");
}
