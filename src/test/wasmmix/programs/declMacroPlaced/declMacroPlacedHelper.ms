import { declareText } from "./declMacroPlacedMacro";

declareText("suffix", "!!");
console.log("helper top");

export function suffixLength(): int32 {
	return suffix.length as int32;
}
