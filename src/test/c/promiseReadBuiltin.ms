import { compileToC } from "../helpers";

const decl = "@builtin(\"PromiseRead\")\nextern function msPromiseRead<T>(promise: Promise<T>): T;\n";

test "a promise read of an int32 goes through the int32 routine" {
	const result = compileToC(decl + "async function num(): Promise<int32> { return 7; }\nconst p = num();\nconst n: int32 = msPromiseRead(p);");
	assert result.ok;
	assert result.value.contains("msFutureReadInt32__");
}

test "a promise read of a uint8 reads the slot at its own width" {
	const result = compileToC(decl + "async function byte(): Promise<uint8> { return 7; }\nconst p = byte();\nconst n: uint8 = msPromiseRead(p);");
	assert result.ok;
	assert result.value.contains("msFutureValueAt__");
	assert !result.value.contains("msFutureReadInt32__");
}

test "a promise read of a struct copies from the box while the future owns it" {
	const result = compileToC(decl + "struct Pair { a: int32; b: int32; }\nasync function pair(): Promise<Pair> { return { a: 3, b: 4 }; }\nconst p = pair();\nconst v: Pair = msPromiseRead(p);");
	assert result.ok;
	assert result.value.contains("msFutureOwnsValue__");
	assert result.value.contains("msFutureBoxAt__");
}

test "a promise read of a class or null copies from the slot while the future owns it" {
	const result = compileToC(decl + "class Box { v: int32 = 5; }\nasync function box(): Promise<Box | null> { return new Box(); }\nconst p = box();\nconst v: Box | null = msPromiseRead(p);");
	assert result.ok;
	assert result.value.contains("msFutureOwnsValue__");
	assert result.value.contains("msFutureValueAt__");
	assert result.value.contains("msFutureTakeRaw__");
}
