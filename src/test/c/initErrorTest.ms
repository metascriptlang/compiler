import { compileToC } from "../helpers";

function initBody(code: string): string {
	for (const line of code.split("\n")) {
		if (!line.contains("__Init000(void) {")) continue;
		const start = code.indexOf(line + "\n");
		const end = code.indexOf("\n}", start);
		if (end >= 0) return code.slice(start, end);
	}
	return "";
}

const THROWER = `function thrower(n: int32): int32 {
	if (n > 5) throw new Error("big");
	return n;
}
`;

test "initErrorTest: an init with no raising site tests no error flag" {
	const result = compileToC(`console.log("hi");`);
	assert result.ok, result.error;
	const body = initBody(result.value);
	assert body != "", result.value;
	assert !body.contains("msTestErrorFlag"), body;
}

test "initErrorTest: an init that calls a routine that can raise tests the flag after its epilogue" {
	const result = compileToC(THROWER + `console.log(String(thrower(1)));`);
	assert result.ok, result.error;
	const body = initBody(result.value);
	assert body.contains("goto BeforeRet_"), body;
	assert body.indexOf("BeforeRet_: ;") >= 0 && body.indexOf("BeforeRet_: ;") < body.indexOf("msTestErrorFlag();"), body;
}

test "initErrorTest: a raise caught inside the init leaves no flag to test" {
	const result = compileToC(THROWER + `try { console.log(String(thrower(9))); } catch (e) { console.log("caught"); }`);
	assert result.ok, result.error;
	const body = initBody(result.value);
	assert !body.contains("msTestErrorFlag"), body;
}
