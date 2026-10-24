import { assertFmtContains, assertFmtPreservesAst } from "../roundtrip";

test "fmt: an interface method signature prints as written" {
	const src = "interface P {\n\tonPress(): void;\n\tlabel?(n: int32, tag: string): string;\n}";
	assert assertFmtPreservesAst(src);
	assert assertFmtContains(src, "onPress(): void;");
	assert assertFmtContains(src, "label?(n: int32, tag: string): string;");
}

test "fmt: a function-typed property stays a property beside a method signature" {
	const src = "interface P {\n\tf: () => void;\n\tg(): void;\n}";
	assert assertFmtContains(src, "f: () => void;");
	assert assertFmtContains(src, "g(): void;");
}
