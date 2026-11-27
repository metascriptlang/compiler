import {
	addAndReturnOverflow,
	digitAdd2,
	digitAdd3,
	digitMul,
	normalizedLength,
} from "./digits";

export function multiplyResultLength(xLength: int32, yLength: int32): int32 {
	return xLength + yLength;
}

export function multiplySingle(
	result: Span<uint64>,
	digits: Readonly<Span<uint64>>,
	factor: uint64,
): void {
	if (result.length <= digits.length) {
		throw new Error("internal: multiplySingle destination too short");
	}
	let carry: uint64 = 0;
	let high: uint64 = 0;
	for (let i: int32 = 0; i < digits.length; i++) {
		let newHigh: uint64 = 0;
		const low = digitMul(digits[i], factor, newHigh);
		result[i] = digitAdd3(low, high, carry, carry);
		high = newHigh;
	}
	result[digits.length] = carry + high;
	for (let i = digits.length + 1; i < result.length; i++) result[i] = 0;
}

@inline
function accumulate(
	x: Readonly<Ptr<uint64>>,
	y: Readonly<Ptr<uint64>>,
	i: uint64,
	min: uint64,
	max: uint64,
	ref zi: uint64,
	ref carry: uint64,
	ref next: uint64,
	ref nextCarry: uint64,
): void {
	for (let j = min; j <= max; j++) {
		let high: uint64 = 0;
		const low = digitMul(x[j], y[i - j], high);
		let carryBit: uint64 = 0;
		zi = digitAdd2(zi, low, carryBit);
		carry += carryBit;
		next = digitAdd2(next, high, carryBit);
		nextCarry += carryBit;
	}
}

export function multiplySchoolbook(
	result: Span<uint64>,
	x: Readonly<Span<uint64>>,
	y: Readonly<Span<uint64>>,
): void {
	if (x.length < y.length || result.length < x.length + y.length) {
		throw new Error("internal: multiplySchoolbook operand lengths");
	}
	if (x.length == 0 || y.length == 0) {
		for (let k: int32 = 0; k < result.length; k++) result[k] = 0;
		return;
	}
	const xp = x as Readonly<Ptr<uint64>>;
	const yp = y as Readonly<Ptr<uint64>>;
	let next: uint64 = 0;
	let nextCarry: uint64 = 0;
	let carry: uint64 = 0;
	result[0] = digitMul(x[0], y[0], next);
	let i: int32 = 1;
	if (i < y.length) {
		let zi = next;
		next = 0;
		accumulate(xp, yp, i as uint64, 0, 1, zi, carry, next, nextCarry);
		result[i] = zi;
		i++;
	}
	while (i < y.length) {
		let zi = digitAdd2(next, carry, carry);
		next = nextCarry + carry;
		carry = 0;
		nextCarry = 0;
		accumulate(xp, yp, i as uint64, 0, i as uint64, zi, carry, next, nextCarry);
		result[i] = zi;
		i++;
	}
	const loopEnd = x.length + y.length - 2;
	while (i <= loopEnd) {
		const maxX = i < x.length - 1 ? i : x.length - 1;
		const maxY = y.length - 1;
		const minX = i - maxY;
		let zi = digitAdd2(next, carry, carry);
		next = nextCarry + carry;
		carry = 0;
		nextCarry = 0;
		accumulate(xp, yp, i as uint64, minX as uint64, maxX as uint64, zi, carry, next, nextCarry);
		result[i] = zi;
		i++;
	}
	result[i] = digitAdd2(next, carry, carry);
	i++;
	while (i < result.length) {
		result[i] = 0;
		i++;
	}
}

export function multiply(
	result: Span<uint64>,
	x: Readonly<Span<uint64>>,
	y: Readonly<Span<uint64>>,
): void {
	const xLength = normalizedLength(x);
	const yLength = normalizedLength(y);
	if (xLength == 0 || yLength == 0) {
		for (let k: int32 = 0; k < result.length; k++) result[k] = 0;
		return;
	}
	if (xLength < yLength) {
		multiplyNormalized(result, y[0 .. yLength], x[0 .. xLength]);
	} else {
		multiplyNormalized(result, x[0 .. xLength], y[0 .. yLength]);
	}
}

function multiplyNormalized(
	result: Span<uint64>,
	x: Readonly<Span<uint64>>,
	y: Readonly<Span<uint64>>,
): void {
	if (y.length == 1) return multiplySingle(result, x, y[0]);
	multiplySchoolbook(result, x, y);
}

function filled(length: int32, value: uint64): uint64[] {
	const digits: uint64[] = [];
	for (let i: int32 = 0; i < length; i++) digits.push(value);
	return digits;
}

function same(
	left: Readonly<Span<uint64>>,
	right: Readonly<Span<uint64>>,
): boolean {
	if (left.length != right.length) return false;
	for (let i: int32 = 0; i < left.length; i++) {
		if (left[i] != right[i]) return false;
	}
	return true;
}

function nextRandom(state: uint64): uint64 {
	let value = state;
	value ^= value << 13;
	value ^= value >> 7;
	value ^= value << 17;
	return value;
}

function randomDigits(length: int32, seed: uint64): uint64[] {
	const digits: uint64[] = [];
	let state = seed;
	for (let i: int32 = 0; i < length; i++) {
		state = nextRandom(state);
		const pick = state % 5;
		if (pick == 0) digits.push(0);
		else if (pick == 1) digits.push(0xFFFFFFFFFFFFFFFF);
		else digits.push(nextRandom(state));
	}
	return digits;
}

function schoolbookSum(
	x: Readonly<Span<uint64>>,
	y: Readonly<Span<uint64>>,
): uint64[] {
	const sum = filled(x.length + y.length, 0);
	const view: Span<uint64> = sum;
	for (let j: int32 = 0; j < y.length; j++) {
		if (y[j] == 0) continue;
		const partial = filled(x.length + 1, 0);
		multiplySingle(partial, x, y[j]);
		if (addAndReturnOverflow(view[j .. j + x.length + 1], partial) != 0) {
			throw new Error("test: partial product overflowed");
		}
	}
	return sum;
}

test "multiply: one digit by one digit, both at the maximum" {
	const x: uint64[] = [0xFFFFFFFFFFFFFFFF];
	const y: uint64[] = [0xFFFFFFFFFFFFFFFF];
	const expected: uint64[] = [0x1, 0xFFFFFFFFFFFFFFFE];
	const result = filled(2, 0xDEADBEEF);
	multiply(result, x, y);
	assert same(result, expected);
}

test "multiply: two digits by two digits" {
	const x: uint64[] = [0xF2A74DE452E6B438, 0x6513270E269E0D37];
	const y: uint64[] = [0xC5C7FD0A6A3A450, 0xD23F0824128B2F33];
	const expected: uint64[] = [
		0xDB4B33B6C3343180,
		0x9DCCA67F86CC4F1E,
		0x63B9715A38223ACA,
		0x530298F70F6563B7,
	];
	const result = filled(4, 0xDEADBEEF);
	multiply(result, x, y);
	assert same(result, expected);
}

test "multiply: three digits by one digit" {
	const x: uint64[] = [
		0x1818E811892F902B,
		0x9531985D5D9DC9F8,
		0xE8E25D940ED90475,
	];
	const y: uint64[] = [0x36F675CC81E74EF5];
	const expected: uint64[] = [
		0x8E9BBB698A3F1327,
		0x8DD6FDA13840FAFA,
		0xFFAA8AF944F409EE,
		0x31FFF46CA6BBC57D,
	];
	const result = filled(4, 0xDEADBEEF);
	multiply(result, x, y);
	assert same(result, expected);
}

test "multiply: five digits by two digits" {
	const x: uint64[] = [
		0x1600A35A099950D8,
		0x6B0D549B6F03675A,
		0x3D9C172411E20B8F,
		0x8D116ECE1738F7D9,
		0xF21DDB66CAD4A26,
	];
	const y: uint64[] = [0x90C192CFD3AC94AF, 0xF28C105D1FB17C23];
	const expected: uint64[] = [
		0x53317658BAB23A8,
		0xC571FFE22028A13D,
		0x83E2DD1EFB09A16,
		0xF8EAEB32E560A3E,
		0xBBE1C401DE828B3C,
		0x31E44365D943FAF6,
		0xE564B135187C887,
	];
	const result = filled(7, 0xDEADBEEF);
	multiply(result, x, y);
	assert same(result, expected);
}

test "multiply: seven digits by four digits" {
	const x: uint64[] = [
		0xA170B33839263059,
		0x953F48F1A09F76B5,
		0xFD630F1F29D0DA9,
		0x95E60AF593BD04CF,
		0xCB1E29C658CDA14,
		0x3898D190F9EBDACC,
		0x8E81973E0BECD7B0,
	];
	const y: uint64[] = [
		0x2217BEADDBC496CB,
		0x6B4CB2424A23D596,
		0x8A6A63EC24EDE6A4,
		0x922766581E27A1C0,
	];
	const expected: uint64[] = [
		0x7E0035CFD8C07C93,
		0xA0324D7BFAC2FFA2,
		0x18FDF308D340541F,
		0x9D5C3222FAFEBB8A,
		0x4278A824B7143118,
		0x259DDEC16B94DB25,
		0xA81DC11E69243BAA,
		0xD730E0431BB5728C,
		0xA5569994E6C78F67,
		0xD1B03D20FF0A3281,
		0x515BD6F81CD8D9AD,
	];
	const result = filled(11, 0xDEADBEEF);
	multiply(result, x, y);
	assert same(result, expected);
}

test "multiply: operands with zero digits inside" {
	const x: uint64[] = [
		0x8F6D05584EF8AA38,
		0x0,
		0x0,
		0xAE97BA94D0EDA82F,
		0x0,
		0x1A61DBE22E44158B,
	];
	const y: uint64[] = [0x0, 0x923A736994E3BF91, 0x0, 0x301850C5A38FD547];
	const expected: uint64[] = [
		0x0,
		0xF7D7ABCF918031B8,
		0x51ECEC68B3943232,
		0xA317E39389DFCD88,
		0xA8386E3D00E1046,
		0x63BA657F4F764BB6,
		0xAC35A99504FDA8C4,
		0x2FDEDDC340A11588,
		0x8A0C61F00473A08D,
		0x4F4DAB9F8C11F94,
	];
	const result = filled(10, 0xDEADBEEF);
	multiply(result, x, y);
	assert same(result, expected);
}

test "multiply: four all-ones digits by four all-ones digits" {
	const x: uint64[] = [
		0xFFFFFFFFFFFFFFFF,
		0xFFFFFFFFFFFFFFFF,
		0xFFFFFFFFFFFFFFFF,
		0xFFFFFFFFFFFFFFFF,
	];
	const y: uint64[] = [
		0xFFFFFFFFFFFFFFFF,
		0xFFFFFFFFFFFFFFFF,
		0xFFFFFFFFFFFFFFFF,
		0xFFFFFFFFFFFFFFFF,
	];
	const expected: uint64[] = [
		0x1,
		0x0,
		0x0,
		0x0,
		0xFFFFFFFFFFFFFFFE,
		0xFFFFFFFFFFFFFFFF,
		0xFFFFFFFFFFFFFFFF,
		0xFFFFFFFFFFFFFFFF,
	];
	const result = filled(8, 0xDEADBEEF);
	multiply(result, x, y);
	assert same(result, expected);
}

test "multiply: eight all-ones digits by eight all-ones digits" {
	const x: uint64[] = [
		0xFFFFFFFFFFFFFFFF,
		0xFFFFFFFFFFFFFFFF,
		0xFFFFFFFFFFFFFFFF,
		0xFFFFFFFFFFFFFFFF,
		0xFFFFFFFFFFFFFFFF,
		0xFFFFFFFFFFFFFFFF,
		0xFFFFFFFFFFFFFFFF,
		0xFFFFFFFFFFFFFFFF,
	];
	const y: uint64[] = [
		0xFFFFFFFFFFFFFFFF,
		0xFFFFFFFFFFFFFFFF,
		0xFFFFFFFFFFFFFFFF,
		0xFFFFFFFFFFFFFFFF,
		0xFFFFFFFFFFFFFFFF,
		0xFFFFFFFFFFFFFFFF,
		0xFFFFFFFFFFFFFFFF,
		0xFFFFFFFFFFFFFFFF,
	];
	const expected: uint64[] = [
		0x1,
		0x0,
		0x0,
		0x0,
		0x0,
		0x0,
		0x0,
		0x0,
		0xFFFFFFFFFFFFFFFE,
		0xFFFFFFFFFFFFFFFF,
		0xFFFFFFFFFFFFFFFF,
		0xFFFFFFFFFFFFFFFF,
		0xFFFFFFFFFFFFFFFF,
		0xFFFFFFFFFFFFFFFF,
		0xFFFFFFFFFFFFFFFF,
		0xFFFFFFFFFFFFFFFF,
	];
	const result = filled(16, 0xDEADBEEF);
	multiply(result, x, y);
	assert same(result, expected);
}

test "multiply: a result buffer longer than needed is zero filled" {
	const x: uint64[] = [
		0x18F135D25F557203,
		0xB64CE4228C38FB29,
		0x907A70C31012F037,
	];
	const y: uint64[] = [0x9E7769B10F4205B4, 0x7F15052434B9B5DF];
	const expected: uint64[] = [
		0x42B598904514391C,
		0xC59A83695CB6F2FA,
		0x46F2607219E47F84,
		0xDB6888CD3F68181D,
		0x47B89AE2D8270F7F,
		0x0,
		0x0,
		0x0,
		0x0,
	];
	const result = filled(9, 0xDEADBEEF);
	multiply(result, x, y);
	assert same(result, expected);
}

test "multiplySchoolbook: one digit by one digit at the maximum" {
	const x: uint64[] = [0xFFFFFFFFFFFFFFFF];
	const y: uint64[] = [0xFFFFFFFFFFFFFFFF];
	const expected: uint64[] = [0x1, 0xFFFFFFFFFFFFFFFE];
	const result = filled(2, 0xDEADBEEF);
	multiplySchoolbook(result, x, y);
	assert same(result, expected);
}

test "multiplySchoolbook: two digits by two digits" {
	const x: uint64[] = [0x881ED162AE2EB154, 0xC6F877186D76B07E];
	const y: uint64[] = [0x7731AF10506BF2EF, 0xEC66A78795E761D1];
	const expected: uint64[] = [
		0x5C99A9F71F54F56C,
		0x353805700619194D,
		0xBFFEB70E34EAD94C,
		0xB7BCD6FF6FDF38D4,
	];
	const result = filled(4, 0xDEADBEEF);
	multiplySchoolbook(result, x, y);
	assert same(result, expected);
}

test "multiplySchoolbook: seven digits by four digits" {
	const x: uint64[] = [
		0x5C90A9587403E430,
		0x3F98E2774CBD87AD,
		0x2E05319ACB5C7427,
		0xC7A2EA20B2F14C94,
		0x14F4733F3E7D1BFB,
		0x4CDD2055930D6EAF,
		0x7EBFF20686734721,
	];
	const y: uint64[] = [
		0x57EE05CDE00902C7,
		0x72E6CC3ABABCED20,
		0x9BE4BCFC49B64A08,
		0x12BD4ACEFAECBD38,
	];
	const expected: uint64[] = [
		0xDE987AE73C7EC150,
		0x15F5CB6099472202,
		0xA6FA4919549267A0,
		0x8009F0A1F7848AAC,
		0x560940B4AE96080C,
		0x989A80A0EFC71BC4,
		0xBCC4ED348A4FCE00,
		0x9BD32436BCA01C7,
		0xCC02BCACCA97F2ED,
		0x987BE906A5B0C78D,
		0x94737C41AECAB36,
	];
	const result = filled(11, 0xDEADBEEF);
	multiplySchoolbook(result, x, y);
	assert same(result, expected);
}

test "multiplySchoolbook: eight all-ones digits by eight all-ones digits" {
	const x: uint64[] = [
		0xFFFFFFFFFFFFFFFF,
		0xFFFFFFFFFFFFFFFF,
		0xFFFFFFFFFFFFFFFF,
		0xFFFFFFFFFFFFFFFF,
		0xFFFFFFFFFFFFFFFF,
		0xFFFFFFFFFFFFFFFF,
		0xFFFFFFFFFFFFFFFF,
		0xFFFFFFFFFFFFFFFF,
	];
	const y: uint64[] = [
		0xFFFFFFFFFFFFFFFF,
		0xFFFFFFFFFFFFFFFF,
		0xFFFFFFFFFFFFFFFF,
		0xFFFFFFFFFFFFFFFF,
		0xFFFFFFFFFFFFFFFF,
		0xFFFFFFFFFFFFFFFF,
		0xFFFFFFFFFFFFFFFF,
		0xFFFFFFFFFFFFFFFF,
	];
	const expected: uint64[] = [
		0x1,
		0x0,
		0x0,
		0x0,
		0x0,
		0x0,
		0x0,
		0x0,
		0xFFFFFFFFFFFFFFFE,
		0xFFFFFFFFFFFFFFFF,
		0xFFFFFFFFFFFFFFFF,
		0xFFFFFFFFFFFFFFFF,
		0xFFFFFFFFFFFFFFFF,
		0xFFFFFFFFFFFFFFFF,
		0xFFFFFFFFFFFFFFFF,
		0xFFFFFFFFFFFFFFFF,
	];
	const result = filled(16, 0xDEADBEEF);
	multiplySchoolbook(result, x, y);
	assert same(result, expected);
}

test "multiplySingle: three digits by one digit, extra result digits are zeroed" {
	const digits: uint64[] = [
		0x830E07BC1E398F10,
		0x2A3AF4D46B0A18E8,
		0x5790F82EC1D3FCFF,
	];
	const expected: uint64[] = [
		0xD40B76CC5DFED050,
		0xCEE613800679869D,
		0xE0F7FF08B3647395,
		0x51B916FBA307764E,
		0x0,
	];
	const result = filled(5, 0xDEADBEEF);
	multiplySingle(result, digits, 0xEEEACBE226E87555);
	assert same(result, expected);
}

test "multiplySingle: the carry reaches the top digit" {
	const expected: uint64[] = [0x1, 0xFFFFFFFFFFFFFFFE];
	const result = filled(2, 0xDEADBEEF);
	multiplySingle(result, [0xFFFFFFFFFFFFFFFF], 0xFFFFFFFFFFFFFFFF);
	assert same(result, expected);
}

test "multiplySingle: a carry out of every column reaches the top digit" {
	const expected: uint64[] = [
		0x1,
		0xFFFFFFFFFFFFFFFF,
		0xFFFFFFFFFFFFFFFF,
		0xFFFFFFFFFFFFFFFF,
		0xFFFFFFFFFFFFFFFE,
	];
	const result = filled(5, 0xDEADBEEF);
	multiplySingle(
		result,
		[
			0xFFFFFFFFFFFFFFFF,
			0xFFFFFFFFFFFFFFFF,
			0xFFFFFFFFFFFFFFFF,
			0xFFFFFFFFFFFFFFFF,
		],
		0xFFFFFFFFFFFFFFFF,
	);
	assert same(result, expected);
}

test "multiply: a sweep of 2000 operand pairs matches the sum of single-digit products, in both operand orders" {
	let state: uint64 = 88172645463325252;
	for (let n: int32 = 0; n < 2000; n++) {
		state = nextRandom(state);
		const xLength = 1 + (((state >> 8) % 12) as int32);
		const yLength = 1 + (((state >> 24) % 12) as int32);
		const x = randomDigits(xLength, state ^ 0x9E3779B97F4A7C15);
		const y = randomDigits(yLength, state ^ 0xC2B2AE3D27D4EB4F);
		const expected = schoolbookSum(x, y);
		const forward = filled(xLength + yLength, 0xDEADBEEF);
		multiply(forward, x, y);
		assert same(forward, expected);
		const backward = filled(xLength + yLength, 0xDEADBEEF);
		multiply(backward, y, x);
		assert same(backward, expected);
	}
}

test "multiplySchoolbook: a sweep of 2000 operand pairs matches the sum of single-digit products" {
	let state: uint64 = 1234567890123456789;
	for (let n: int32 = 0; n < 2000; n++) {
		state = nextRandom(state);
		const yLength = 1 + (((state >> 8) % 12) as int32);
		const xLength = yLength + (((state >> 24) % 6) as int32);
		const x = randomDigits(xLength, state ^ 0x9E3779B97F4A7C15);
		const y = randomDigits(yLength, state ^ 0xC2B2AE3D27D4EB4F);
		if (x[xLength - 1] == 0 || y[yLength - 1] == 0) continue;
		const expected = schoolbookSum(x, y);
		const result = filled(xLength + yLength, 0xDEADBEEF);
		multiplySchoolbook(result, x, y);
		assert same(result, expected);
	}
}

test "multiply: an empty operand clears the whole result" {
	const result = filled(4, 0xDEADBEEF);
	const empty: uint64[] = [];
	multiply(result, empty, [1, 2]);
	assert same(result, [0, 0, 0, 0]);
	const second = filled(4, 0xDEADBEEF);
	multiply(second, [1, 2], empty);
	assert same(second, [0, 0, 0, 0]);
}

test "multiply: an operand of zero digits clears the whole result" {
	const result = filled(4, 0xDEADBEEF);
	multiply(result, [0, 0], [5, 6]);
	assert same(result, [0, 0, 0, 0]);
}

test "multiply: operands with leading zero digits give the same product as without" {
	const result = filled(6, 0xDEADBEEF);
	multiply(result, [3, 4, 0, 0], [5, 6, 0]);
	assert same(result, [15, 38, 24, 0, 0, 0]);
}

test "multiplyResultLength: is the sum of the operand lengths" {
	assert multiplyResultLength(0, 0) == 0;
	assert multiplyResultLength(3, 5) == 8;
	assert multiplyResultLength(12, 1) == 13;
}

test "multiplySchoolbook: a result shorter than the operands throws" {
	let threw = false;
	const result = filled(3, 0);
	try {
		multiplySchoolbook(result, [1, 2], [3, 4]);
	} catch (e) {
		threw = true;
	}
	assert threw;
}

test "multiplySchoolbook: operands in the wrong order throw" {
	let threw = false;
	const result = filled(5, 0);
	try {
		multiplySchoolbook(result, [1, 2], [3, 4, 5]);
	} catch (e) {
		threw = true;
	}
	assert threw;
}

test "multiplySingle: a zero factor writes all zeros" {
	const result = filled(4, 0xDEADBEEF);
	multiplySingle(result, [5, 6, 7], 0);
	assert same(result, [0, 0, 0, 0]);
}
