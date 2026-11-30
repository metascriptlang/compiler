import * as digits from "std/core/bigint/digits";
import * as multiply from "std/core/bigint/multiply";
import * as divide from "std/core/bigint/divide";
import * as bitwise from "std/core/bigint/bitwise";

@passC("-Isrc/test/crypto/oracle");
@passC("-Ivendor/mbedtls/tf-psa-crypto/include");
@passC("-Ivendor/mbedtls/tf-psa-crypto/core");
@passC("-Ivendor/mbedtls/tf-psa-crypto/drivers/builtin/include");
@passC("-Ivendor/mbedtls/tf-psa-crypto/drivers/builtin/src");
@passC('-DMBEDTLS_CONFIG_FILE="<mbedtls/mbedtlsConfig.h>"');
@passC("-DMBEDTLS_DECLARE_PRIVATE_IDENTIFIERS");

@compile("vendor/mbedtls/tf-psa-crypto/drivers/builtin/src/bignum.c");
@compile("vendor/mbedtls/tf-psa-crypto/drivers/builtin/src/bignum_core.c");
@compile("vendor/mbedtls/tf-psa-crypto/drivers/builtin/src/constant_time.c");
@compile("vendor/mbedtls/tf-psa-crypto/drivers/builtin/src/platform_util.c");
@compile("vendor/mbedtls/tf-psa-crypto/drivers/builtin/src/platform.c");

@include("src/test/c/bigintOracle.h");
@compile("src/test/c/bigintOracle.c");
extern function oracleAdd(
	aNeg: int32,
	a: Readonly<Span<uint64>>,
	bNeg: int32,
	b: Readonly<Span<uint64>>,
	out: Span<uint64>,
): int32 from "msBigintOracleAdd";
extern function oracleSub(
	aNeg: int32,
	a: Readonly<Span<uint64>>,
	bNeg: int32,
	b: Readonly<Span<uint64>>,
	out: Span<uint64>,
): int32 from "msBigintOracleSub";
extern function oracleMul(
	aNeg: int32,
	a: Readonly<Span<uint64>>,
	bNeg: int32,
	b: Readonly<Span<uint64>>,
	out: Span<uint64>,
): int32 from "msBigintOracleMul";
extern function oracleQuo(
	aNeg: int32,
	a: Readonly<Span<uint64>>,
	bNeg: int32,
	b: Readonly<Span<uint64>>,
	out: Span<uint64>,
): int32 from "msBigintOracleQuo";
extern function oracleRem(
	aNeg: int32,
	a: Readonly<Span<uint64>>,
	bNeg: int32,
	b: Readonly<Span<uint64>>,
	out: Span<uint64>,
): int32 from "msBigintOracleRem";
extern function oracleCmpAbs(
	a: Readonly<Span<uint64>>,
	b: Readonly<Span<uint64>>,
): int32 from "msBigintOracleCompareAbs";
extern function oracleShr(
	aNeg: int32,
	a: Readonly<Span<uint64>>,
	bits: int64,
	out: Span<uint64>,
): int32 from "msBigintOracleShiftRightFloor";
extern function oracleShl(
	aNeg: int32,
	a: Readonly<Span<uint64>>,
	bits: int64,
	out: Span<uint64>,
): int32 from "msBigintOracleShiftLeft";
extern function oracleMod(
	aNeg: int32,
	a: Readonly<Span<uint64>>,
	bits: int64,
	out: Span<uint64>,
): int32 from "msBigintOracleModPow2";

enum Op {
	Add,

	Sub,

	Mul,

	Quotient,

	Remainder,
}
enum ShiftOp {
	RightFloor,
	Left,
	ModPow2,
}

function flag(negative: boolean): int32 {
	return negative ? 1 : 0;
}

function oracleBinary(
	op: Op,
	result: Span<uint64>,
	left: Readonly<Span<uint64>>,
	leftNegative: boolean,
	right: Readonly<Span<uint64>>,
	rightNegative: boolean,
): boolean {
	const a = flag(leftNegative);
	const b = flag(rightNegative);
	return match (op) {
		Op.Add => oracleAdd(a, left, b, right, result) != 0,
		Op.Sub => oracleSub(a, left, b, right, result) != 0,
		Op.Mul => oracleMul(a, left, b, right, result) != 0,
		Op.Quotient => oracleQuo(a, left, b, right, result) != 0,
		Op.Remainder => oracleRem(a, left, b, right, result) != 0,
	};
}

function oracleShift(
	op: ShiftOp,
	result: Span<uint64>,
	digits: Readonly<Span<uint64>>,
	negative: boolean,
	bits: int64,
): boolean {
	const a = flag(negative);
	return match (op) {
		ShiftOp.RightFloor => oracleShr(a, digits, bits, result) != 0,
		ShiftOp.Left => oracleShl(a, digits, bits, result) != 0,
		ShiftOp.ModPow2 => oracleMod(a, digits, bits, result) != 0,
	};
}

function oracleCompareMagnitude(
	left: Readonly<Span<uint64>>,
	right: Readonly<Span<uint64>>,
): int32 {
	return oracleCmpAbs(left, right);
}

class Rng {
	state: uint64;
}

function next(rng: Rng): uint64 {
	let x = rng.state;
	x = x ^ (x << 13);
	x = x ^ (x >> 7);
	x = x ^ (x << 17);
	rng.state = x;
	return x;
}

function below(rng: Rng, bound: int32): int32 {
	return (next(rng) % (bound as uint64)) as int32;
}

function biasedDigit(rng: Rng, previous: uint64): uint64 {
	return match (below(rng, 8)) {
		0 => 0,
		1 => 1,
		2 => 0x8000000000000000,
		3 => 0xFFFFFFFFFFFFFFFF,
		4 => previous,
		_ => next(rng),
	};
}

function randomDigits(rng: Rng, maxLength: int32): uint64[] {
	return randomDigitsIn(rng, 0, maxLength);
}

function randomDigitsIn(
	rng: Rng,
	minLength: int32,
	maxLength: int32,
): uint64[] {
	const digits = new Array<uint64>(
		minLength + below(rng, maxLength - minLength + 1),
	);
	const biased = below(rng, 4) != 0;
	let previous: uint64 = 0;
	for (let i = 0; i < digits.length; i++) {
		previous = biased ? biasedDigit(rng, previous) : next(rng);
		digits[i] = previous;
	}
	return digits;
}

function isZero(digits: Readonly<Span<uint64>>): boolean {
	for (let i = 0; i < digits.length; i++) if (digits[i] != 0) return false;
	return true;
}

function sameDigits(
	left: Readonly<Span<uint64>>,
	right: Readonly<Span<uint64>>,
): boolean {
	if (left.length != right.length) return false;
	for (let i = 0; i < left.length; i++) if (left[i] != right[i]) return false;
	return true;
}

function sign(value: int32): int32 {
	return value > 0 ? 1 : value < 0 ? -1 : 0;
}

function sameSigned(
	expected: Readonly<Span<uint64>>,
	expectedNegative: boolean,
	actual: Readonly<Span<uint64>>,
	actualNegative: boolean,
): boolean {
	if (!sameDigits(expected, actual)) return false;
	return isZero(expected) || expectedNegative == actualNegative;
}

function pinBinary(
	op: Op,
	aNeg: boolean,
	a: uint64[],
	bNeg: boolean,
	b: uint64[],
	expectedNeg: boolean,
	expected: uint64[],
): boolean {
	const out = new Array<uint64>(a.length + b.length + 2);
	const negative = oracleBinary(op, out, a, aNeg, b, bNeg);
	const padded = new Array<uint64>(out.length);
	for (let i = 0; i < expected.length; i++) padded[i] = expected[i];
	return sameSigned(padded, expectedNeg, out, negative);
}

function pinShift(
	op: ShiftOp,
	aNeg: boolean,
	a: uint64[],
	bits: int64,
	expectedNeg: boolean,
	expected: uint64[],
): boolean {
	const out = new Array<uint64>(a.length + 4);
	const negative = oracleShift(op, out, a, aNeg, bits);
	const padded = new Array<uint64>(out.length);
	for (let i = 0; i < expected.length; i++) padded[i] = expected[i];
	return sameSigned(padded, expectedNeg, out, negative);
}

function pinCompare(a: uint64[], b: uint64[], expected: int32): boolean {
	return oracleCompareMagnitude(a, b) == expected;
}

const sweepCases = 6000;
const sweepLength = 6;
const sweepSeed: uint64 = 0x9E3779B97F4A7C15;

test "the oracle adds signed operands" {
	assert pinBinary(
		Op.Add,
		false,
		[0xFFFFFFFFFFFFFFFF, 0xFFFFFFFFFFFFFFFF],
		false,
		[0x5, 0x1],
		false,
		[0x4, 0x1, 0x1],
	), "pinBinary 1";
	assert pinBinary(
		Op.Add,
		true,
		[0xFFFFFFFFFFFFFFFF, 0xFFFFFFFFFFFFFFFF],
		false,
		[0x5, 0x1],
		true,
		[0xFFFFFFFFFFFFFFFA, 0xFFFFFFFFFFFFFFFE],
	), "pinBinary 2";
	assert pinBinary(
		Op.Add,
		false,
		[0xFFFFFFFFFFFFFFFF, 0xFFFFFFFFFFFFFFFF],
		true,
		[0x5, 0x1],
		false,
		[0xFFFFFFFFFFFFFFFA, 0xFFFFFFFFFFFFFFFE],
	), "pinBinary 3";
	assert pinBinary(
		Op.Add,
		true,
		[0xFFFFFFFFFFFFFFFF, 0xFFFFFFFFFFFFFFFF],
		true,
		[0x5, 0x1],
		true,
		[0x4, 0x1, 0x1],
	), "pinBinary 4";
	assert pinBinary(
		Op.Add,
		false,
		[0x5, 0x1],
		false,
		[0xFFFFFFFFFFFFFFFF, 0xFFFFFFFFFFFFFFFF],
		false,
		[0x4, 0x1, 0x1],
	), "pinBinary 5";
	assert pinBinary(
		Op.Add,
		true,
		[0x5, 0x1],
		false,
		[0xFFFFFFFFFFFFFFFF, 0xFFFFFFFFFFFFFFFF],
		false,
		[0xFFFFFFFFFFFFFFFA, 0xFFFFFFFFFFFFFFFE],
	), "pinBinary 6";
	assert pinBinary(
		Op.Add,
		false,
		[0x3, 0x5],
		false,
		[0x7, 0x3],
		false,
		[0xA, 0x8],
	), "pinBinary 7";
	assert pinBinary(
		Op.Add,
		true,
		[0x3, 0x5],
		false,
		[0x3, 0x5],
		false,
		new Array<uint64>(0),
	), "pinBinary 8";
	assert pinBinary(
		Op.Add,
		false,
		[0xFFFFFFFFFFFFFFFF, 0xFFFFFFFFFFFFFFFF, 0xFFFFFFFFFFFFFFFF],
		true,
		[0x1],
		false,
		[0xFFFFFFFFFFFFFFFE, 0xFFFFFFFFFFFFFFFF, 0xFFFFFFFFFFFFFFFF],
	), "pinBinary 9";
}

test "the oracle subtracts signed operands" {
	assert pinBinary(
		Op.Sub,
		false,
		[0xFFFFFFFFFFFFFFFF, 0xFFFFFFFFFFFFFFFF],
		false,
		[0x5, 0x1],
		false,
		[0xFFFFFFFFFFFFFFFA, 0xFFFFFFFFFFFFFFFE],
	), "pinBinary 10";
	assert pinBinary(
		Op.Sub,
		true,
		[0xFFFFFFFFFFFFFFFF, 0xFFFFFFFFFFFFFFFF],
		false,
		[0x5, 0x1],
		true,
		[0x4, 0x1, 0x1],
	), "pinBinary 11";
	assert pinBinary(
		Op.Sub,
		false,
		[0xFFFFFFFFFFFFFFFF, 0xFFFFFFFFFFFFFFFF],
		true,
		[0x5, 0x1],
		false,
		[0x4, 0x1, 0x1],
	), "pinBinary 12";
	assert pinBinary(
		Op.Sub,
		true,
		[0xFFFFFFFFFFFFFFFF, 0xFFFFFFFFFFFFFFFF],
		true,
		[0x5, 0x1],
		true,
		[0xFFFFFFFFFFFFFFFA, 0xFFFFFFFFFFFFFFFE],
	), "pinBinary 13";
	assert pinBinary(
		Op.Sub,
		false,
		[0x5, 0x1],
		false,
		[0xFFFFFFFFFFFFFFFF, 0xFFFFFFFFFFFFFFFF],
		true,
		[0xFFFFFFFFFFFFFFFA, 0xFFFFFFFFFFFFFFFE],
	), "pinBinary 14";
	assert pinBinary(
		Op.Sub,
		true,
		[0x5, 0x1],
		false,
		[0xFFFFFFFFFFFFFFFF, 0xFFFFFFFFFFFFFFFF],
		true,
		[0x4, 0x1, 0x1],
	), "pinBinary 15";
	assert pinBinary(
		Op.Sub,
		false,
		[0x3, 0x5],
		false,
		[0x7, 0x3],
		false,
		[0xFFFFFFFFFFFFFFFC, 0x1],
	), "pinBinary 16";
	assert pinBinary(
		Op.Sub,
		true,
		[0x3, 0x5],
		false,
		[0x3, 0x5],
		true,
		[0x6, 0xA],
	), "pinBinary 17";
	assert pinBinary(
		Op.Sub,
		false,
		[0xFFFFFFFFFFFFFFFF, 0xFFFFFFFFFFFFFFFF, 0xFFFFFFFFFFFFFFFF],
		true,
		[0x1],
		false,
		[0x0, 0x0, 0x0, 0x1],
	), "pinBinary 18";
}

test "the oracle multiplies signed operands" {
	assert pinBinary(
		Op.Mul,
		false,
		[0xFFFFFFFFFFFFFFFF, 0xFFFFFFFFFFFFFFFF],
		false,
		[0x5, 0x1],
		false,
		[0xFFFFFFFFFFFFFFFB, 0xFFFFFFFFFFFFFFFE, 0x4, 0x1],
	), "pinBinary 19";
	assert pinBinary(
		Op.Mul,
		true,
		[0xFFFFFFFFFFFFFFFF, 0xFFFFFFFFFFFFFFFF],
		false,
		[0x5, 0x1],
		true,
		[0xFFFFFFFFFFFFFFFB, 0xFFFFFFFFFFFFFFFE, 0x4, 0x1],
	), "pinBinary 20";
	assert pinBinary(
		Op.Mul,
		false,
		[0xFFFFFFFFFFFFFFFF, 0xFFFFFFFFFFFFFFFF],
		true,
		[0x5, 0x1],
		true,
		[0xFFFFFFFFFFFFFFFB, 0xFFFFFFFFFFFFFFFE, 0x4, 0x1],
	), "pinBinary 21";
	assert pinBinary(
		Op.Mul,
		true,
		[0xFFFFFFFFFFFFFFFF, 0xFFFFFFFFFFFFFFFF],
		true,
		[0x5, 0x1],
		false,
		[0xFFFFFFFFFFFFFFFB, 0xFFFFFFFFFFFFFFFE, 0x4, 0x1],
	), "pinBinary 22";
	assert pinBinary(
		Op.Mul,
		false,
		[0x5, 0x1],
		false,
		[0xFFFFFFFFFFFFFFFF, 0xFFFFFFFFFFFFFFFF],
		false,
		[0xFFFFFFFFFFFFFFFB, 0xFFFFFFFFFFFFFFFE, 0x4, 0x1],
	), "pinBinary 23";
	assert pinBinary(
		Op.Mul,
		true,
		[0x5, 0x1],
		false,
		[0xFFFFFFFFFFFFFFFF, 0xFFFFFFFFFFFFFFFF],
		true,
		[0xFFFFFFFFFFFFFFFB, 0xFFFFFFFFFFFFFFFE, 0x4, 0x1],
	), "pinBinary 24";
	assert pinBinary(
		Op.Mul,
		false,
		[0x3, 0x5],
		false,
		[0x7, 0x3],
		false,
		[0x15, 0x2C, 0xF],
	), "pinBinary 25";
	assert pinBinary(
		Op.Mul,
		true,
		[0x3, 0x5],
		false,
		[0x3, 0x5],
		true,
		[0x9, 0x1E, 0x19],
	), "pinBinary 26";
	assert pinBinary(
		Op.Mul,
		false,
		[0xFFFFFFFFFFFFFFFF, 0xFFFFFFFFFFFFFFFF, 0xFFFFFFFFFFFFFFFF],
		true,
		[0x1],
		true,
		[0xFFFFFFFFFFFFFFFF, 0xFFFFFFFFFFFFFFFF, 0xFFFFFFFFFFFFFFFF],
	), "pinBinary 27";
}

test "the oracle divides truncating toward zero" {
	assert pinBinary(Op.Quotient, true, [0x3, 0x7], false, [0x0, 0x2], true, [
		0x3,
	]), "pinBinary 28";
	assert pinBinary(
		Op.Quotient,
		true,
		[0x7, 0x0, 0x4],
		false,
		[0x3, 0x2],
		true,
		[0xFFFFFFFFFFFFFFFD, 0x1],
	), "pinBinary 29";
	assert pinBinary(
		Op.Quotient,
		false,
		[0x7, 0x0, 0x4],
		true,
		[0x3, 0x2],
		true,
		[0xFFFFFFFFFFFFFFFD, 0x1],
	), "pinBinary 30";
	assert pinBinary(
		Op.Quotient,
		true,
		[0x7, 0x0, 0x4],
		true,
		[0x3, 0x2],
		false,
		[0xFFFFFFFFFFFFFFFD, 0x1],
	), "pinBinary 31";
	assert pinBinary(Op.Quotient, true, [0x7], false, [0x2], true, [
		0x3,
	]), "pinBinary 32";
	assert pinBinary(Op.Quotient, false, [0x7], true, [0x2], true, [
		0x3,
	]), "pinBinary 33";
	assert pinBinary(
		Op.Quotient,
		true,
		[0xFFFFFFFFFFFFFFFB, 0xFFFFFFFFFFFFFFFE, 0x4, 0x1],
		false,
		[0xFFFFFFFFFFFFFFFF, 0xFFFFFFFFFFFFFFFF],
		true,
		[0x5, 0x1],
	), "pinBinary 34";
	assert pinBinary(
		Op.Quotient,
		false,
		[0x6, 0x0, 0xFFFFFFFFFFFFFFFE, 0xFFFFFFFFFFFFFFFF],
		true,
		[0xFFFFFFFFFFFFFFFF, 0xFFFFFFFFFFFFFFFF],
		true,
		[0xFFFFFFFFFFFFFFFF, 0xFFFFFFFFFFFFFFFF],
	), "pinBinary 35";
}

test "the oracle remainder takes the dividend's sign" {
	assert pinBinary(
		Op.Remainder,
		true,
		[0x3, 0x7],
		false,
		[0x0, 0x2],
		true,
		[0x3, 0x1],
	), "pinBinary 36";
	assert pinBinary(
		Op.Remainder,
		true,
		[0x7, 0x0, 0x4],
		false,
		[0x3, 0x2],
		true,
		[0x10],
	), "pinBinary 37";
	assert pinBinary(
		Op.Remainder,
		false,
		[0x7, 0x0, 0x4],
		true,
		[0x3, 0x2],
		false,
		[0x10],
	), "pinBinary 38";
	assert pinBinary(
		Op.Remainder,
		true,
		[0x7, 0x0, 0x4],
		true,
		[0x3, 0x2],
		true,
		[0x10],
	), "pinBinary 39";
	assert pinBinary(Op.Remainder, true, [0x7], false, [0x2], true, [
		0x1,
	]), "pinBinary 40";
	assert pinBinary(Op.Remainder, false, [0x7], true, [0x2], false, [
		0x1,
	]), "pinBinary 41";
	assert pinBinary(
		Op.Remainder,
		true,
		[0xFFFFFFFFFFFFFFFB, 0xFFFFFFFFFFFFFFFE, 0x4, 0x1],
		false,
		[0xFFFFFFFFFFFFFFFF, 0xFFFFFFFFFFFFFFFF],
		false,
		new Array<uint64>(0),
	), "pinBinary 42";
	assert pinBinary(
		Op.Remainder,
		false,
		[0x6, 0x0, 0xFFFFFFFFFFFFFFFE, 0xFFFFFFFFFFFFFFFF],
		true,
		[0xFFFFFFFFFFFFFFFF, 0xFFFFFFFFFFFFFFFF],
		false,
		[0x5],
	), "pinBinary 43";
}

test "the oracle compares magnitudes and ignores sign" {
	assert pinCompare(
		[0xFFFFFFFFFFFFFFFF, 0xFFFFFFFFFFFFFFFF],
		[0x5, 0x1],
		1,
	), "pinCompare 44";
	assert pinCompare(
		[0x5, 0x1],
		[0xFFFFFFFFFFFFFFFF, 0xFFFFFFFFFFFFFFFF],
		-1,
	), "pinCompare 45";
	assert pinCompare(
		[0xFFFFFFFFFFFFFFFF, 0xFFFFFFFFFFFFFFFF],
		[0xFFFFFFFFFFFFFFFF, 0xFFFFFFFFFFFFFFFF],
		0,
	), "pinCompare 46";
	assert pinCompare(
		new Array<uint64>(0),
		new Array<uint64>(0),
		0,
	), "pinCompare 47";
	assert pinCompare(new Array<uint64>(0), [0x1], -1), "pinCompare 48";
	assert pinCompare(
		[0xFFFFFFFFFFFFFFFF, 0xFFFFFFFFFFFFFFFF],
		[0x5, 0x1],
		1,
	), "pinCompare 49";
	assert pinCompare(
		[0x0, 0x0, 0x1],
		[0xFFFFFFFFFFFFFFFF, 0xFFFFFFFFFFFFFFFF],
		1,
	), "pinCompare 50";
}

test "the oracle shifts right flooring a negative value" {
	assert pinShift(
		ShiftOp.RightFloor,
		true,
		[0x1, 0x0, 0x4],
		1,
		true,
		[0x1, 0x0, 0x2],
	), "pinShift 51";
	assert pinShift(ShiftOp.RightFloor, true, [0x0, 0x0, 0x4], 130, true, [
		0x1,
	]), "pinShift 52";
	assert pinShift(ShiftOp.RightFloor, true, [0x1, 0x0, 0x4], 130, true, [
		0x2,
	]), "pinShift 53";
	assert pinShift(ShiftOp.RightFloor, true, [0x1, 0x0, 0x4], 200, true, [
		0x1,
	]), "pinShift 54";
	assert pinShift(ShiftOp.RightFloor, true, [0x1], 1, true, [
		0x1,
	]), "pinShift 55";
	assert pinShift(ShiftOp.RightFloor, true, [0x1], 64, true, [
		0x1,
	]), "pinShift 56";
	assert pinShift(
		ShiftOp.RightFloor,
		false,
		[0x1, 0x0, 0x4],
		64,
		false,
		[0x0, 0x4],
	), "pinShift 57";
	assert pinShift(ShiftOp.RightFloor, true, [0x0, 0x1], 64, true, [
		0x1,
	]), "pinShift 58";
	assert pinShift(ShiftOp.RightFloor, true, [0x1, 0x1], 64, true, [
		0x2,
	]), "pinShift 59";
	assert pinShift(
		ShiftOp.RightFloor,
		false,
		new Array<uint64>(0),
		5,
		false,
		new Array<uint64>(0),
	), "pinShift 60";
	assert pinShift(
		ShiftOp.RightFloor,
		false,
		[0xFFFFFFFFFFFFFFFF, 0xFFFFFFFFFFFFFFFF],
		3,
		false,
		[0xFFFFFFFFFFFFFFFF, 0x1FFFFFFFFFFFFFFF],
	), "pinShift 61";
}

test "the oracle shifts left" {
	assert pinShift(
		ShiftOp.Left,
		true,
		[0x1, 0x40],
		1,
		true,
		[0x2, 0x80],
	), "pinShift 62";
	assert pinShift(
		ShiftOp.Left,
		false,
		[0xFFFFFFFFFFFFFFFF, 0xFFFFFFFFFFFFFFFF],
		64,
		false,
		[0x0, 0xFFFFFFFFFFFFFFFF, 0xFFFFFFFFFFFFFFFF],
	), "pinShift 63";
	assert pinShift(
		ShiftOp.Left,
		true,
		[0xFFFFFFFFFFFFFFFF, 0xFFFFFFFFFFFFFFFF],
		3,
		true,
		[0xFFFFFFFFFFFFFFF8, 0xFFFFFFFFFFFFFFFF, 0x7],
	), "pinShift 64";
	assert pinShift(
		ShiftOp.Left,
		false,
		[0x5],
		200,
		false,
		[0x0, 0x0, 0x0, 0x500],
	), "pinShift 65";
	assert pinShift(
		ShiftOp.Left,
		false,
		new Array<uint64>(0),
		9,
		false,
		new Array<uint64>(0),
	), "pinShift 66";
}

test "the oracle reduces modulo a power of two into the non-negative range" {
	assert pinShift(ShiftOp.ModPow2, true, [0x1], 64, false, [
		0xFFFFFFFFFFFFFFFF,
	]), "pinShift 67";
	assert pinShift(ShiftOp.ModPow2, true, [0x1, 0x1], 64, false, [
		0xFFFFFFFFFFFFFFFF,
	]), "pinShift 68";
	assert pinShift(
		ShiftOp.ModPow2,
		true,
		[0x0, 0x40],
		64,
		false,
		new Array<uint64>(0),
	), "pinShift 69";
	assert pinShift(
		ShiftOp.ModPow2,
		true,
		[0xFFFFFFFFFFFFFFFF, 0xFFFFFFFFFFFFFFFF],
		100,
		false,
		[0x1],
	), "pinShift 70";
	assert pinShift(
		ShiftOp.ModPow2,
		false,
		[0xFFFFFFFFFFFFFFFF, 0xFFFFFFFFFFFFFFFF],
		100,
		false,
		[0xFFFFFFFFFFFFFFFF, 0xFFFFFFFFF],
	), "pinShift 71";
	assert pinShift(ShiftOp.ModPow2, false, [0x9, 0x1], 64, false, [
		0x9,
	]), "pinShift 72";
	assert pinShift(
		ShiftOp.ModPow2,
		true,
		[0xFFFFFFFFFFFFFFFF, 0xFFFFFFFFFFFFFFFF],
		128,
		false,
		[0x1],
	), "pinShift 73";
	assert pinShift(
		ShiftOp.ModPow2,
		true,
		[0xFFFFFFFFFFFFFFFF, 0xFFFFFFFFFFFFFFFF],
		129,
		false,
		[0x1, 0x0, 0x1],
	), "pinShift 74";
	assert pinShift(
		ShiftOp.ModPow2,
		false,
		[0x7],
		0,
		false,
		new Array<uint64>(0),
	), "pinShift 75";
}

function randomNegative(rng: Rng): boolean {
	return below(rng, 2) == 0;
}

function sweepAdd(): int32 {
	const rng = new Rng();
	rng.state = sweepSeed;
	for (let i = 0; i < sweepCases; i++) {
		const a = randomDigits(rng, sweepLength);
		const b = randomDigits(rng, sweepLength);
		const length = digits.addResultLength(a.length, b.length);
		const actual = new Array<uint64>(length);
		const expected = new Array<uint64>(length);
		digits.add(actual, a, b);
		oracleBinary(Op.Add, expected, a, false, b, false);
		if (!sameDigits(expected, actual)) return i;
	}
	return -1;
}

function sweepSubtract(): int32 {
	const rng = new Rng();
	rng.state = sweepSeed;
	for (let i = 0; i < sweepCases; i++) {
		let a = randomDigits(rng, sweepLength);
		let b = randomDigits(rng, sweepLength);
		if (oracleCompareMagnitude(a, b) < 0) {
			const swap = a;
			a = b;
			b = swap;
		}
		const length = digits.subtractResultLength(a.length, b.length);
		const actual = new Array<uint64>(length);
		const expected = new Array<uint64>(length);
		digits.subtract(actual, a, b);
		oracleBinary(Op.Sub, expected, a, false, b, false);
		if (!sameDigits(expected, actual)) return i;
	}
	return -1;
}

function sweepAddSigned(): int32 {
	const rng = new Rng();
	rng.state = sweepSeed;
	for (let i = 0; i < sweepCases; i++) {
		const a = randomDigits(rng, sweepLength);
		const b = randomDigits(rng, sweepLength);
		const aNeg = randomNegative(rng);
		const bNeg = randomNegative(rng);
		const length = digits.addSignedResultLength(
			a.length,
			b.length,
			aNeg == bNeg,
		);
		const actual = new Array<uint64>(length);
		const expected = new Array<uint64>(length);
		const actualNeg = digits.addSigned(actual, a, aNeg, b, bNeg);
		const expectedNeg = oracleBinary(Op.Add, expected, a, aNeg, b, bNeg);
		if (!sameSigned(expected, expectedNeg, actual, actualNeg)) return i;
	}
	return -1;
}

function sweepSubtractSigned(): int32 {
	const rng = new Rng();
	rng.state = sweepSeed;
	for (let i = 0; i < sweepCases; i++) {
		const a = randomDigits(rng, sweepLength);
		const b = randomDigits(rng, sweepLength);
		const aNeg = randomNegative(rng);
		const bNeg = randomNegative(rng);
		const length = digits.subtractSignedResultLength(
			a.length,
			b.length,
			aNeg == bNeg,
		);
		const actual = new Array<uint64>(length);
		const expected = new Array<uint64>(length);
		const actualNeg = digits.subtractSigned(actual, a, aNeg, b, bNeg);
		const expectedNeg = oracleBinary(Op.Sub, expected, a, aNeg, b, bNeg);
		if (!sameSigned(expected, expectedNeg, actual, actualNeg)) return i;
	}
	return -1;
}

function sweepCompare(): int32 {
	const rng = new Rng();
	rng.state = sweepSeed;
	for (let i = 0; i < sweepCases; i++) {
		const a = randomDigits(rng, sweepLength);
		const b = below(rng, 4) == 0 ? a : randomDigits(rng, sweepLength);
		if (sign(digits.compare(a, b)) != oracleCompareMagnitude(a, b)) return i;
	}
	return -1;
}

function sweepAddOne(): int32 {
	const rng = new Rng();
	rng.state = sweepSeed;
	for (let i = 0; i < sweepCases; i++) {
		const a = randomDigits(rng, sweepLength);
		const one: uint64[] = [1];
		const actual = new Array<uint64>(a.length + 1);
		const expected = new Array<uint64>(a.length + 1);
		digits.addOne(actual, a);
		oracleBinary(Op.Add, expected, a, false, one, false);
		if (!sameDigits(expected, actual)) return i;
	}
	return -1;
}

function sweepSubtractOne(): int32 {
	const rng = new Rng();
	rng.state = sweepSeed;
	for (let i = 0; i < sweepCases; i++) {
		const a = randomDigits(rng, sweepLength);
		if (isZero(a)) continue;
		const one: uint64[] = [1];
		const actual = new Array<uint64>(a.length);
		const expected = new Array<uint64>(a.length);
		digits.subtractOne(actual, a);
		oracleBinary(Op.Sub, expected, a, false, one, false);
		if (!sameDigits(expected, actual)) return i;
	}
	return -1;
}

test "the generator covers empty, zero-led and full-length operands" {
	const rng = new Rng();
	rng.state = sweepSeed;
	let empty = 0;
	let zeroLed = 0;
	let full = 0;
	for (let i = 0; i < sweepCases; i++) {
		const a = randomDigits(rng, sweepLength);
		if (a.length == 0) empty++;
		if (a.length == sweepLength) full++;
		if (a.length > 0 && a[a.length - 1] == 0) zeroLed++;
	}
	assert empty > 100 && zeroLed > 100 && full > 100, "generator shape";
}

test "add matches the oracle" {
	assert sweepAdd() == -1, "first differing case";
}

test "subtract matches the oracle" {
	assert sweepSubtract() == -1, "first differing case";
}

test "addSigned matches the oracle" {
	assert sweepAddSigned() == -1, "first differing case";
}

test "subtractSigned matches the oracle" {
	assert sweepSubtractSigned() == -1, "first differing case";
}

test "compare orders like the oracle" {
	assert sweepCompare() == -1, "first differing case";
}

test "addOne matches the oracle" {
	assert sweepAddOne() == -1, "first differing case";
}

test "subtractOne matches the oracle" {
	assert sweepSubtractOne() == -1, "first differing case";
}

const longCases = 400;

enum DivisionKernel {
	Divide,
	Modulo,
	Schoolbook,
}

function digitAt(digits: Readonly<Span<uint64>>, index: int32): uint64 {
	return index < digits.length ? digits[index] : 0;
}

function sameMagnitude(
	left: Readonly<Span<uint64>>,
	right: Readonly<Span<uint64>>,
): boolean {
	const length = left.length > right.length ? left.length : right.length;
	for (let i = 0; i < length; i++) {
		if (digitAt(left, i) != digitAt(right, i)) return false;
	}
	return true;
}

function sameSignedMagnitude(
	expected: Readonly<Span<uint64>>,
	expectedNegative: boolean,
	actual: Readonly<Span<uint64>>,
	actualNegative: boolean,
): boolean {
	if (!sameMagnitude(expected, actual)) return false;
	return isZero(expected) || expectedNegative == actualNegative;
}

function trimmed(source: Readonly<Span<uint64>>): uint64[] {
	const copy = new Array<uint64>(digits.normalizedLength(source));
	for (let i = 0; i < copy.length; i++) copy[i] = source[i];
	return copy;
}

function randomShift(rng: Rng): int32 {
	if (below(rng, 3) == 0) return (below(rng, 3) + 1) * 64 + below(rng, 3) - 1;
	return below(rng, 201);
}

function randomBitCount(rng: Rng): int32 {
	if (below(rng, 3) == 0) return (below(rng, 3) + 1) * 64 + below(rng, 3) - 1;
	return below(rng, 200) + 1;
}

function sweepMultiply(
	cases: int32,
	minLength: int32,
	maxLength: int32,
): int32 {
	const rng = new Rng();
	rng.state = sweepSeed;
	for (let i = 0; i < cases; i++) {
		const a = randomDigitsIn(rng, minLength, maxLength);
		const b = randomDigitsIn(rng, minLength, maxLength);
		const length = multiply.multiplyResultLength(a.length, b.length);
		const expected = new Array<uint64>(length);
		const forward = new Array<uint64>(length);
		const backward = new Array<uint64>(length);
		oracleBinary(Op.Mul, expected, a, false, b, false);
		multiply.multiply(forward, a, b);
		multiply.multiply(backward, b, a);
		if (!sameDigits(expected, forward)) return i;
		if (!sameDigits(expected, backward)) return i;
	}
	return -1;
}

function sweepMultiplySchoolbook(): int32 {
	const rng = new Rng();
	rng.state = sweepSeed;
	for (let i = 0; i < sweepCases; i++) {
		const a = trimmed(randomDigits(rng, sweepLength));
		const b = trimmed(randomDigits(rng, sweepLength));
		const x = a.length >= b.length ? a : b;
		const y = a.length >= b.length ? b : a;
		const length = multiply.multiplyResultLength(x.length, y.length);
		const expected = new Array<uint64>(length);
		const actual = new Array<uint64>(length);
		oracleBinary(Op.Mul, expected, x, false, y, false);
		multiply.multiplySchoolbook(actual, x, y);
		if (!sameDigits(expected, actual)) return i;
	}
	return -1;
}

function sweepDivision(
	kernel: DivisionKernel,
	cases: int32,
	minDividend: int32,
	maxDividend: int32,
	minDivisor: int32,
	maxDivisor: int32,
): int32 {
	const rng = new Rng();
	rng.state = sweepSeed;
	for (let i = 0; i < cases; i++) {
		const dividend = randomDigitsIn(rng, minDividend, maxDividend);
		let divisor = randomDigitsIn(rng, minDivisor, maxDivisor);
		if (dividend.length <= maxDivisor && below(rng, 4) == 0) divisor = dividend;
		if (digits.normalizedLength(divisor) == 0) divisor = [next(rng) | 1];
		const dividendLength = digits.normalizedLength(dividend);
		const divisorLength = digits.normalizedLength(divisor);
		const quotientLength =
			dividendLength >= divisorLength
				? divide.divideResultLength(dividendLength, divisorLength)
				: 1;
		const remainderLength = divide.moduloResultLength(divisorLength);
		const expectedQuotient = new Array<uint64>(quotientLength);
		const expectedRemainder = new Array<uint64>(remainderLength);
		oracleBinary(
			Op.Quotient,
			expectedQuotient,
			dividend,
			false,
			divisor,
			false,
		);
		oracleBinary(
			Op.Remainder,
			expectedRemainder,
			dividend,
			false,
			divisor,
			false,
		);
		if (kernel == DivisionKernel.Divide) {
			const actual = new Array<uint64>(quotientLength);
			divide.divide(actual, dividend, divisor);
			if (!sameDigits(expectedQuotient, actual)) return i;
		} else if (kernel == DivisionKernel.Modulo) {
			const actual = new Array<uint64>(remainderLength);
			divide.modulo(actual, dividend, divisor);
			if (!sameDigits(expectedRemainder, actual)) return i;
		} else {
			if (divisorLength < 2 || dividendLength < divisorLength) continue;
			const a = trimmed(dividend);
			const b = trimmed(divisor);
			const both = new Array<uint64>(quotientLength);
			const bothRemainder = new Array<uint64>(remainderLength);
			divide.divideSchoolbook(both, bothRemainder, a, b);
			if (!sameDigits(expectedQuotient, both)) return i;
			if (!sameDigits(expectedRemainder, bothRemainder)) return i;
			const onlyQuotient = new Array<uint64>(quotientLength);
			divide.divideSchoolbook(onlyQuotient, new Array<uint64>(0), a, b);
			if (!sameDigits(expectedQuotient, onlyQuotient)) return i;
			const onlyRemainder = new Array<uint64>(remainderLength);
			divide.divideSchoolbook(new Array<uint64>(0), onlyRemainder, a, b);
			if (!sameDigits(expectedRemainder, onlyRemainder)) return i;
		}
	}
	return -1;
}

function sweepLeftShift(): int32 {
	const rng = new Rng();
	rng.state = sweepSeed;
	for (let i = 0; i < sweepCases; i++) {
		const a = randomDigits(rng, sweepLength);
		if (a.length == 0) continue;
		const shift = randomShift(rng);
		const length = bitwise.leftShiftResultLength(a, shift as uint64);
		const actual = new Array<uint64>(length);
		const expected = new Array<uint64>(a.length + 5);
		bitwise.leftShift(actual, a, shift as uint64);
		oracleShift(ShiftOp.Left, expected, a, false, shift as int64);
		if (!sameMagnitude(expected, actual)) return i;
	}
	return -1;
}

function sweepRightShift(): int32 {
	const rng = new Rng();
	rng.state = sweepSeed;
	const one: uint64[] = [1];
	for (let i = 0; i < sweepCases; i++) {
		const a = trimmed(randomDigits(rng, sweepLength));
		const negative = a.length > 0 && randomNegative(rng);
		const shift = randomShift(rng);
		const expected = new Array<uint64>(a.length + 2);
		const expectedNegative = oracleShift(
			ShiftOp.RightFloor,
			expected,
			a,
			negative,
			shift as int64,
		);
		const shape = bitwise.rightShiftResultLength(a, negative, shift as uint64);
		if (shape.length == 0) {
			if (negative) {
				if (!expectedNegative || !sameMagnitude(expected, one)) return i;
			} else if (!isZero(expected)) {
				return i;
			}
			continue;
		}
		const actual = new Array<uint64>(shape.length);
		bitwise.rightShift(actual, a, shift as uint64, shape.mustRoundDown);
		if (!sameSignedMagnitude(expected, expectedNegative, actual, negative)) {
			return i;
		}
	}
	return -1;
}

function sweepAsUintNPos(): int32 {
	const rng = new Rng();
	rng.state = sweepSeed;
	for (let i = 0; i < sweepCases; i++) {
		const a = trimmed(randomDigits(rng, sweepLength));
		const n = randomBitCount(rng);
		const expected = new Array<uint64>(a.length + (n - 1) / 64 + 2);
		oracleShift(ShiftOp.ModPow2, expected, a, false, n as int64);
		const length = bitwise.asUintNPosResultLength(a, n);
		if (length == -1) {
			if (!sameMagnitude(expected, a)) return i;
			continue;
		}
		const actual = new Array<uint64>(length);
		bitwise.asUintNPos(actual, a, n);
		if (!sameMagnitude(expected, actual)) return i;
	}
	return -1;
}

function sweepAsUintNNeg(): int32 {
	const rng = new Rng();
	rng.state = sweepSeed;
	for (let i = 0; i < sweepCases; i++) {
		const a = trimmed(randomDigits(rng, sweepLength));
		if (a.length == 0) continue;
		const n = randomBitCount(rng);
		const length = bitwise.asUintNNegResultLength(n);
		const actual = new Array<uint64>(length);
		const expected = new Array<uint64>(length + 1);
		bitwise.asUintNNeg(actual, a, n);
		oracleShift(ShiftOp.ModPow2, expected, a, true, n as int64);
		if (!sameMagnitude(expected, actual)) return i;
	}
	return -1;
}

function oracleAsIntN(
	result: Span<uint64>,
	value: Readonly<Span<uint64>>,
	negative: boolean,
	n: int32,
): boolean {
	const room = result.length;
	const residue = new Array<uint64>(room);
	oracleShift(ShiftOp.ModPow2, residue, value, negative, n as int64);
	const one: uint64[] = [1];
	const half = new Array<uint64>(room);
	oracleShift(ShiftOp.Left, half, one, false, (n - 1) as int64);
	if (oracleCompareMagnitude(residue, half) < 0) {
		for (let i = 0; i < room; i++) result[i] = residue[i];
		return false;
	}
	const modulus = new Array<uint64>(room);
	oracleShift(ShiftOp.Left, modulus, one, false, n as int64);
	return oracleBinary(Op.Sub, result, residue, false, modulus, false);
}

function powerOfTwoNeighbour(rng: Rng, n: int32): uint64[] {
	const edge = new Array<uint64>((n - 1) / 64 + 1);
	edge[edge.length - 1] = (1 as uint64) << (((n - 1) % 64) as uint64);
	if (below(rng, 2) == 0) edge[0] = edge[0] | 1;
	return edge;
}

function sweepAsIntN(): int32 {
	const rng = new Rng();
	rng.state = sweepSeed;
	for (let i = 0; i < sweepCases; i++) {
		const n = randomBitCount(rng);
		const a =
			below(rng, 4) == 0
				? powerOfTwoNeighbour(rng, n)
				: trimmed(randomDigits(rng, sweepLength));
		const negative = a.length > 0 && randomNegative(rng);
		const expected = new Array<uint64>((n - 1) / 64 + 2);
		const expectedNegative = oracleAsIntN(expected, a, negative, n);
		const length = bitwise.asIntNResultLength(a, negative, n);
		if (length == -1) {
			if (!sameSignedMagnitude(expected, expectedNegative, a, negative)) {
				return i;
			}
			continue;
		}
		const actual = new Array<uint64>(length);
		const actualNegative = bitwise.asIntN(actual, a, negative, n);
		if (
			!sameSignedMagnitude(expected, expectedNegative, actual, actualNegative)
		) {
			return i;
		}
	}
	return -1;
}

test "multiply matches the oracle" {
	assert sweepMultiply(sweepCases, 0, sweepLength) ==
		-1, "first differing case";
}

test "multiply matches the oracle on long operands" {
	assert sweepMultiply(longCases, 20, 160) == -1, "first differing case";
}

test "multiplySchoolbook matches the oracle" {
	assert sweepMultiplySchoolbook() == -1, "first differing case";
}

test "divide matches the oracle" {
	assert sweepDivision(
		DivisionKernel.Divide,
		sweepCases,
		0,
		sweepLength,
		0,
		sweepLength,
	) == -1, "first differing case";
}

test "modulo matches the oracle" {
	assert sweepDivision(
		DivisionKernel.Modulo,
		sweepCases,
		0,
		sweepLength,
		0,
		sweepLength,
	) == -1, "first differing case";
}

test "divideSchoolbook matches the oracle in each output mode" {
	assert sweepDivision(
		DivisionKernel.Schoolbook,
		sweepCases,
		0,
		sweepLength,
		0,
		sweepLength,
	) == -1, "first differing case";
}

test "divide matches the oracle on long operands" {
	assert sweepDivision(DivisionKernel.Divide, longCases, 20, 130, 2, 64) ==
		-1, "first differing case";
}

test "modulo matches the oracle on long operands" {
	assert sweepDivision(DivisionKernel.Modulo, longCases, 20, 130, 2, 64) ==
		-1, "first differing case";
}

test "divideSchoolbook matches the oracle on long operands" {
	assert sweepDivision(DivisionKernel.Schoolbook, longCases, 20, 130, 2, 64) ==
		-1, "first differing case";
}

test "leftShift matches the oracle" {
	assert sweepLeftShift() == -1, "first differing case";
}

test "rightShift matches the oracle floor in both signs" {
	assert sweepRightShift() == -1, "first differing case";
}

test "asUintNPos matches the oracle" {
	assert sweepAsUintNPos() == -1, "first differing case";
}

test "asUintNNeg matches the oracle" {
	assert sweepAsUintNNeg() == -1, "first differing case";
}

test "asIntN matches the oracle" {
	assert sweepAsIntN() == -1, "first differing case";
}
