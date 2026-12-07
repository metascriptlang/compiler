// Parity program — an @intDefine const takes the project's define of its own name, so a fixed array sized by
// it, arithmetic on it and a `when` on the define all see 6; the initializer 4 is the value without a define.
//
// @stdout: 6 9 12 defined
// @exit: 0

@intDefine const intDefineSlots: uint64 = 4;
let slots: uint8[intDefineSlots];
slots[5] = 9;
let route = "default";
when (intDefineSlots == 6) {
	route = "defined";
}
console.log(`${slots.length} ${slots[5]} ${intDefineSlots * 2} ${route}`);
