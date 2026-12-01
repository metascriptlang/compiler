import { compileToC } from "../helpers";
import { hostTargetInfo } from "../../checker/types";

test "compiler raises: array iteration defects carry a message and stop at the mutation" {
	const c = compileToC("function f(values: string[]): int32 { let visited: int32 = 0; try { for (const value of values) { visited += 1; values.pop(); } } catch (error) { visited = -1; } return visited; }", hostTargetInfo(), false, true);
	if (!c.ok) throw new Error(c.error);
	const text = c.value;
	assert text.contains(`msRaiseUnreachable("unreachable: the length of the array changed while iterating over it")`), text;
}

test "a for-of over a string iterates the string it started with when the body rebinds the variable" {
	let text = "ab";
	let visited: int32 = 0;
	let message = "";
	try {
		for (const value of text) {
			visited += 1;
			text = text + "c";
		}
	} catch (error) {
		message = error.message;
	}
	assert visited == 2;
	assert message == "", message;
}

