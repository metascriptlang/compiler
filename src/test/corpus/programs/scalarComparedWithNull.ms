// @stdout: generic=present,present,present int32=present,false,true float64=present,true boolean=present,false uint8=false,true char=true enum=true distinct=true calls=1,true nullable=present,absent array=32,0,1,0|1,0,2|0,5
// @stdout: 7,0,1,0
// note: a value whose type cannot hold null (an integer, a float, a boolean, a char, an enum, a distinct over one, or a generic T instantiated with one) compared with `null` or `undefined` answers false for `==`/`===` and true for `!=`/`!==` whatever it holds, 0 and false included, on either side; an operand with effects still runs once. A nullable `int32 | null` holding 0 stays distinct from one holding null, and an integer array prints its zeros. Same output on every backend.

enum Color { Red, Green }
type Id = distinct int32;

function present<T>(x: T): string { return x != null ? "present" : "absent"; }

let calls = 0;
function counted(): int32 {
	calls = calls + 1;
	return 0;
}

function main(): void {
	const generic = `${present(0 as int32)},${present(0.0 as float64)},${present(false)}`;
	const z: int32 = 0;
	const f: float64 = 0;
	const b: boolean = false;
	const u: uint8 = 0;
	const c: char = 0 as char;
	const e: Color = Color.Red;
	const id = 0 as Id;
	const viaCall = counted() != null;
	const some: int32 | null = 0;
	const none: int32 | null = null;
	console.log(`generic=${generic} int32=${z != null ? "present" : "absent"},${null == z},${z !== undefined} float64=${f != null ? "present" : "absent"},${null !== f} boolean=${b != null ? "present" : "absent"},${b === null} uint8=${u === null},${u != undefined} char=${c != null} enum=${e != null} distinct=${id != null} calls=${calls},${viaCall} nullable=${present(some)},${none != null ? "present" : "absent"} array=${[32, 0, 1, 0] as uint8[]}|${[1, 0, 2] as int32[]}|${[0, 5] as uint16[]}`);
}

main();
console.log([7, 0, 1, 0] as uint8[]);
