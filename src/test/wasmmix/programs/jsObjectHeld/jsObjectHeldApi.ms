when (js) {
	export extern class Crate {}
	export extern function jsCrate(weight: int32): Crate from "({ weight: # })";
	export extern function jsWeight(c: Crate): int32 from "(#).weight";
}
