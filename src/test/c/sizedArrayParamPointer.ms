// A sized array parameter goes by pointer like a struct over the pointer threshold (NIM-REF AN-5), const when the
// callee does not write it. Runtime behaviour: corpus `sizedArrayParamKeepsCallersValue`.

import { compileToC } from "../helpers";

test "a Readonly and a plain sized array parameter take a const pointer and the call passes the address" {
	const c = compileToC(`
function sumArr(x: Readonly<uint64[6]>): uint64 { return x[0] + x[5]; }
function sumPlain(x: uint64[6]): uint64 { return x[0] + x[5]; }
const a: uint64[6] = [1, 2, 3, 4, 5, 6];
function main(): void { console.log(sumArr(a) + sumPlain(a)); }
`);
	assert c.ok;
	assert c.value.contains("sumArr__") && c.value.contains("(const msSizedArray_uint64_t_6* x_p0)");
	assert !c.value.contains("(msSizedArray_uint64_t_6 x_p0)");
	assert c.value.contains("(&(a__") || c.value.contains("(&a__");
}

test "a small sized array and a generic instance take the pointer too" {
	const c = compileToC(`
function pick(x: uint8[2]): uint8 { return x[1]; }
function sum<T>(x: T[4]): T { return x[0] + x[3]; }
const s: uint8[2] = [3, 4];
const q: uint64[4] = [1, 2, 3, 4];
function main(): void { console.log(pick(s) + sum<uint64>(q)); }
`);
	assert c.ok;
	assert c.value.contains("(const msSizedArray_uint8_t_2* x_p0)");
	assert c.value.contains("(const msSizedArray_uint64_t_4* x_p0)");
	assert !c.value.contains("(msSizedArray_uint8_t_2 x_p0)");
	assert !c.value.contains("(msSizedArray_uint64_t_4 x_p0)");
}
