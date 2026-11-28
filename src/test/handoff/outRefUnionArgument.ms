// An out or ref parameter of a union writes the caller's variable in place, so the variable must be that union
// (no `satisfies` here: the held-member forms of this rule are in satisfiesHeldMemberAliases.ms).
import { hasError, strictErrorCount } from "./helpers";

test "outRefUnionArgument: an out parameter of a union refuses a variable declared as one member" {
	assert hasError("function setW(out x: string | number): void { x = \"s\"; }\nlet n: number = 1;\nsetW(n);", "is written in place");
	assert strictErrorCount("function setW(out x: string | number): void { x = \"s\"; }\nlet n: string | number = 1;\nsetW(n);\nconsole.log(n);") == 0;
}

test "outRefUnionArgument: an out or ref parameter forwarded to one of the same union or nullable type is accepted" {
	for (const slot of ["string | number", "string | null", "int32 | null"]) {
		const wide = slot == "string | number" ? "\"s\"" : "null";
		for (const mode of ["ref", "out"]) {
			const callee = "function setW(" + mode + " x: " + slot + "): void { x = " + wide + "; }\n";
			assert strictErrorCount(callee + "function forward(" + mode + " y: " + slot + "): void { setW(y); }\nlet v: " + slot + " = " + wide + ";\nforward(v);") == 0;
		}
	}
}
