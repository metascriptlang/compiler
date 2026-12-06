import { declareText } from "./declMacroPlacedMacro";
import { suffixLength } from "./declMacroPlacedHelper";

declareText("greeting", "hello from a macro");
console.log("placed top");

@wasm
export function greetingLength(): int32 {
	return (greeting.length as int32) + suffixLength();
}
