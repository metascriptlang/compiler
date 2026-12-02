// @stdout: 3 15 21 36
// @exit: 0
// note: a parameter, local or field spelled like a C keyword (`asm`, `register`, `restrict`, `_Bool`, `inline`, `volatile`) or a C23 or GNU one (`typeof_unqual`, `alignas`, `constexpr`, `nullptr`, `static_assert`, `thread_local`, `_BitInt`, `_Decimal32`) is escaped in the emitted C. `asm` used to reach the C compiler as written: "invalid parameter name: 'asm' is a keyword".

function len(asm: string): number { return asm.length; }
class P { asm: number = 1; register: number = 2; restrict: number = 3; _Bool: number = 4; inline: number = 5; volatile: number = 6; }
function f(register: number, restrict: number, _Bool: number, inline: number, volatile: number): number {
	const asm = register + restrict;
	let typeof_unqual = _Bool + inline;
	return asm + typeof_unqual + volatile;
}
const p = new P();
const spelled = len("abc") + " " + f(1, 2, 3, 4, 5) + " " + (p.asm + p.register + p.restrict + p._Bool + p.inline + p.volatile);
const alignas = 1; const alignof = 2; const constexpr = 3; const nullptr = 4; const static_assert = 5; const thread_local = 6; const _BitInt = 7; const _Decimal32 = 8;
console.log(spelled + " " + (alignas + alignof + constexpr + nullptr + static_assert + thread_local + _BitInt + _Decimal32));
