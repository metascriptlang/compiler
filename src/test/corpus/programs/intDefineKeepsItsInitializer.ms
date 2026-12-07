// Parity program — an @intDefine const with no define of its name keeps its initializer, which sizes a fixed array
// and folds in arithmetic as a plain const does.
//
// @stdout: 4 9 8 default
// @exit: 0

@intDefine const intDefineKept: int32 = 4;
let slots: uint8[intDefineKept];
slots[3] = 9;
let route = "default";
when (intDefineKept == 6) {
	route = "defined";
}
console.log(`${slots.length} ${slots[3]} ${intDefineKept * 2} ${route}`);
