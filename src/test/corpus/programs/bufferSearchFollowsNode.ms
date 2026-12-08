// note: Buffer's indexOf, lastIndexOf and includes give Node v24's result on every backend: the offset clamped to int32 and truncated, NaN as the start of the direction, a negative one counted from the end; the value read as the low byte of value >>> 0; number and Buffer needles.
// @stdout: number offset -1: indexOf(2)=3 lastIndexOf(2)=3 includes(1)=false empty=-1 -1 false
// @stdout: number offset -2: indexOf(2)=3 lastIndexOf(2)=1 includes(1)=false empty=-1 -1 false
// @stdout: number offset -3: indexOf(2)=1 lastIndexOf(2)=1 includes(1)=false empty=-1 -1 false
// @stdout: number offset -4: indexOf(2)=1 lastIndexOf(2)=-1 includes(1)=true empty=-1 -1 false
// @stdout: number offset -5: indexOf(2)=1 lastIndexOf(2)=-1 includes(1)=true empty=-1 -1 false
// @stdout: number offset -100: indexOf(2)=1 lastIndexOf(2)=-1 includes(1)=true empty=-1 -1 false
// @stdout: number offset 0: indexOf(2)=1 lastIndexOf(2)=-1 includes(1)=true empty=-1 -1 false
// @stdout: number offset 1: indexOf(2)=1 lastIndexOf(2)=1 includes(1)=false empty=-1 -1 false
// @stdout: number offset 1.5: indexOf(2)=1 lastIndexOf(2)=1 includes(1)=false empty=-1 -1 false
// @stdout: number offset -1.5: indexOf(2)=3 lastIndexOf(2)=3 includes(1)=false empty=-1 -1 false
// @stdout: number offset 2.5: indexOf(2)=3 lastIndexOf(2)=1 includes(1)=false empty=-1 -1 false
// @stdout: number offset 3: indexOf(2)=3 lastIndexOf(2)=3 includes(1)=false empty=-1 -1 false
// @stdout: number offset 4: indexOf(2)=-1 lastIndexOf(2)=3 includes(1)=false empty=-1 -1 false
// @stdout: number offset 5: indexOf(2)=-1 lastIndexOf(2)=3 includes(1)=false empty=-1 -1 false
// @stdout: number offset 100: indexOf(2)=-1 lastIndexOf(2)=3 includes(1)=false empty=-1 -1 false
// @stdout: number offset NaN: indexOf(2)=1 lastIndexOf(2)=3 includes(1)=true empty=-1 -1 false
// @stdout: number offset Infinity: indexOf(2)=-1 lastIndexOf(2)=3 includes(1)=false empty=-1 -1 false
// @stdout: number offset -Infinity: indexOf(2)=1 lastIndexOf(2)=-1 includes(1)=true empty=-1 -1 false
// @stdout: number offset 2147483648: indexOf(2)=-1 lastIndexOf(2)=3 includes(1)=false empty=-1 -1 false
// @stdout: number offset -2147483649: indexOf(2)=1 lastIndexOf(2)=-1 includes(1)=true empty=-1 -1 false
// @stdout: number offset 9007199254740994: indexOf(2)=-1 lastIndexOf(2)=3 includes(1)=false empty=-1 -1 false
// @stdout: number offset 1e+300: indexOf(2)=-1 lastIndexOf(2)=3 includes(1)=false empty=-1 -1 false
// @stdout: number offset -1e+300: indexOf(2)=1 lastIndexOf(2)=-1 includes(1)=true empty=-1 -1 false
// @stdout: number value 2: indexOf=1 lastIndexOf=3 includes=true
// @stdout: number value 258: indexOf=1 lastIndexOf=3 includes=true
// @stdout: number value -254: indexOf=1 lastIndexOf=3 includes=true
// @stdout: number value 2.7: indexOf=1 lastIndexOf=3 includes=true
// @stdout: number value -1: indexOf=4 lastIndexOf=4 includes=true
// @stdout: number value -0.5: indexOf=5 lastIndexOf=5 includes=true
// @stdout: number value NaN: indexOf=5 lastIndexOf=5 includes=true
// @stdout: number value Infinity: indexOf=5 lastIndexOf=5 includes=true
// @stdout: number value -Infinity: indexOf=5 lastIndexOf=5 includes=true
// @stdout: number value 1e+300: indexOf=5 lastIndexOf=5 includes=true
// @stdout: number value 4294967298: indexOf=1 lastIndexOf=3 includes=true
// @stdout: number value 9007199254740996: indexOf=-1 lastIndexOf=-1 includes=false
// @stdout: int32 offset: 3 1 1 -1 false true
// @stdout: literal offset: 3 1 1 -1 false true
// @stdout: default offset: 1 true false
// @stdout: buffer [2,3] offset -1: indexOf=-1 lastIndexOf=1 includes=false empty=-1 -1
// @stdout: buffer [2,3] offset -2: indexOf=-1 lastIndexOf=1 includes=false empty=-1 -1
// @stdout: buffer [2,3] offset -3: indexOf=1 lastIndexOf=1 includes=true empty=-1 -1
// @stdout: buffer [2,3] offset -5: indexOf=1 lastIndexOf=-1 includes=true empty=-1 -1
// @stdout: buffer [2,3] offset -100: indexOf=1 lastIndexOf=-1 includes=true empty=-1 -1
// @stdout: buffer [2,3] offset 0: indexOf=1 lastIndexOf=-1 includes=true empty=-1 -1
// @stdout: buffer [2,3] offset 1: indexOf=1 lastIndexOf=1 includes=true empty=-1 -1
// @stdout: buffer [2,3] offset 1.5: indexOf=1 lastIndexOf=1 includes=true empty=-1 -1
// @stdout: buffer [2,3] offset 3: indexOf=-1 lastIndexOf=1 includes=false empty=-1 -1
// @stdout: buffer [2,3] offset 4: indexOf=-1 lastIndexOf=1 includes=false empty=-1 -1
// @stdout: buffer [2,3] offset 5: indexOf=-1 lastIndexOf=1 includes=false empty=-1 -1
// @stdout: buffer [2,3] offset NaN: indexOf=1 lastIndexOf=1 includes=true empty=-1 -1
// @stdout: buffer [2,3] offset Infinity: indexOf=-1 lastIndexOf=1 includes=false empty=-1 -1
// @stdout: buffer [2,3] offset -Infinity: indexOf=1 lastIndexOf=-1 includes=true empty=-1 -1
// @stdout: buffer [2,3] offset 1e+300: indexOf=-1 lastIndexOf=1 includes=false empty=-1 -1
// @stdout: buffer [2] offset -1: indexOf=3 lastIndexOf=3 includes=true empty=-1 -1
// @stdout: buffer [2] offset -2: indexOf=3 lastIndexOf=1 includes=true empty=-1 -1
// @stdout: buffer [2] offset -3: indexOf=1 lastIndexOf=1 includes=true empty=-1 -1
// @stdout: buffer [2] offset -5: indexOf=1 lastIndexOf=-1 includes=true empty=-1 -1
// @stdout: buffer [2] offset -100: indexOf=1 lastIndexOf=-1 includes=true empty=-1 -1
// @stdout: buffer [2] offset 0: indexOf=1 lastIndexOf=-1 includes=true empty=-1 -1
// @stdout: buffer [2] offset 1: indexOf=1 lastIndexOf=1 includes=true empty=-1 -1
// @stdout: buffer [2] offset 1.5: indexOf=1 lastIndexOf=1 includes=true empty=-1 -1
// @stdout: buffer [2] offset 3: indexOf=3 lastIndexOf=3 includes=true empty=-1 -1
// @stdout: buffer [2] offset 4: indexOf=-1 lastIndexOf=3 includes=false empty=-1 -1
// @stdout: buffer [2] offset 5: indexOf=-1 lastIndexOf=3 includes=false empty=-1 -1
// @stdout: buffer [2] offset NaN: indexOf=1 lastIndexOf=3 includes=true empty=-1 -1
// @stdout: buffer [2] offset Infinity: indexOf=-1 lastIndexOf=3 includes=false empty=-1 -1
// @stdout: buffer [2] offset -Infinity: indexOf=1 lastIndexOf=-1 includes=true empty=-1 -1
// @stdout: buffer [2] offset 1e+300: indexOf=-1 lastIndexOf=3 includes=false empty=-1 -1
// @stdout: buffer [] offset -1: indexOf=3 lastIndexOf=3 includes=true empty=0 0
// @stdout: buffer [] offset -2: indexOf=2 lastIndexOf=2 includes=true empty=0 0
// @stdout: buffer [] offset -3: indexOf=1 lastIndexOf=1 includes=true empty=0 0
// @stdout: buffer [] offset -5: indexOf=0 lastIndexOf=0 includes=true empty=0 0
// @stdout: buffer [] offset -100: indexOf=0 lastIndexOf=0 includes=true empty=0 0
// @stdout: buffer [] offset 0: indexOf=0 lastIndexOf=0 includes=true empty=0 0
// @stdout: buffer [] offset 1: indexOf=1 lastIndexOf=1 includes=true empty=0 0
// @stdout: buffer [] offset 1.5: indexOf=1 lastIndexOf=1 includes=true empty=0 0
// @stdout: buffer [] offset 3: indexOf=3 lastIndexOf=3 includes=true empty=0 0
// @stdout: buffer [] offset 4: indexOf=4 lastIndexOf=4 includes=true empty=0 0
// @stdout: buffer [] offset 5: indexOf=4 lastIndexOf=4 includes=true empty=0 0
// @stdout: buffer [] offset NaN: indexOf=0 lastIndexOf=4 includes=true empty=0 0
// @stdout: buffer [] offset Infinity: indexOf=4 lastIndexOf=4 includes=true empty=0 0
// @stdout: buffer [] offset -Infinity: indexOf=0 lastIndexOf=0 includes=true empty=0 0
// @stdout: buffer [] offset 1e+300: indexOf=4 lastIndexOf=4 includes=true empty=0 0
// @stdout: buffer [1,2,3,2,1] offset -1: indexOf=-1 lastIndexOf=-1 includes=false empty=-1 -1
// @stdout: buffer [1,2,3,2,1] offset -2: indexOf=-1 lastIndexOf=-1 includes=false empty=-1 -1
// @stdout: buffer [1,2,3,2,1] offset -3: indexOf=-1 lastIndexOf=-1 includes=false empty=-1 -1
// @stdout: buffer [1,2,3,2,1] offset -5: indexOf=-1 lastIndexOf=-1 includes=false empty=-1 -1
// @stdout: buffer [1,2,3,2,1] offset -100: indexOf=-1 lastIndexOf=-1 includes=false empty=-1 -1
// @stdout: buffer [1,2,3,2,1] offset 0: indexOf=-1 lastIndexOf=-1 includes=false empty=-1 -1
// @stdout: buffer [1,2,3,2,1] offset 1: indexOf=-1 lastIndexOf=-1 includes=false empty=-1 -1
// @stdout: buffer [1,2,3,2,1] offset 1.5: indexOf=-1 lastIndexOf=-1 includes=false empty=-1 -1
// @stdout: buffer [1,2,3,2,1] offset 3: indexOf=-1 lastIndexOf=-1 includes=false empty=-1 -1
// @stdout: buffer [1,2,3,2,1] offset 4: indexOf=-1 lastIndexOf=-1 includes=false empty=-1 -1
// @stdout: buffer [1,2,3,2,1] offset 5: indexOf=-1 lastIndexOf=-1 includes=false empty=-1 -1
// @stdout: buffer [1,2,3,2,1] offset NaN: indexOf=-1 lastIndexOf=-1 includes=false empty=-1 -1
// @stdout: buffer [1,2,3,2,1] offset Infinity: indexOf=-1 lastIndexOf=-1 includes=false empty=-1 -1
// @stdout: buffer [1,2,3,2,1] offset -Infinity: indexOf=-1 lastIndexOf=-1 includes=false empty=-1 -1
// @stdout: buffer [1,2,3,2,1] offset 1e+300: indexOf=-1 lastIndexOf=-1 includes=false empty=-1 -1
// @stdout: buffer [3,2] offset -1: indexOf=-1 lastIndexOf=2 includes=false empty=-1 -1
// @stdout: buffer [3,2] offset -2: indexOf=2 lastIndexOf=2 includes=true empty=-1 -1
// @stdout: buffer [3,2] offset -3: indexOf=2 lastIndexOf=-1 includes=true empty=-1 -1
// @stdout: buffer [3,2] offset -5: indexOf=2 lastIndexOf=-1 includes=true empty=-1 -1
// @stdout: buffer [3,2] offset -100: indexOf=2 lastIndexOf=-1 includes=true empty=-1 -1
// @stdout: buffer [3,2] offset 0: indexOf=2 lastIndexOf=-1 includes=true empty=-1 -1
// @stdout: buffer [3,2] offset 1: indexOf=2 lastIndexOf=-1 includes=true empty=-1 -1
// @stdout: buffer [3,2] offset 1.5: indexOf=2 lastIndexOf=-1 includes=true empty=-1 -1
// @stdout: buffer [3,2] offset 3: indexOf=-1 lastIndexOf=2 includes=false empty=-1 -1
// @stdout: buffer [3,2] offset 4: indexOf=-1 lastIndexOf=2 includes=false empty=-1 -1
// @stdout: buffer [3,2] offset 5: indexOf=-1 lastIndexOf=2 includes=false empty=-1 -1
// @stdout: buffer [3,2] offset NaN: indexOf=2 lastIndexOf=2 includes=true empty=-1 -1
// @stdout: buffer [3,2] offset Infinity: indexOf=-1 lastIndexOf=2 includes=false empty=-1 -1
// @stdout: buffer [3,2] offset -Infinity: indexOf=2 lastIndexOf=-1 includes=true empty=-1 -1
// @stdout: buffer [3,2] offset 1e+300: indexOf=-1 lastIndexOf=2 includes=false empty=-1 -1

function thrown(error: Error): string {
	const kind = error instanceof RangeError ? "RangeError" : error instanceof TypeError ? "TypeError" : "Error";
	return `throws ${kind}: ${error.message}`;
}

function cell(f: () => string): string {
	try {
		return f();
	} catch (error) {
		return thrown(error as Error);
	}
}

const hay = Buffer.fromArray([1, 2, 3, 2]);
const empty = Buffer.alloc(0);
const OFFSETS: number[] = [
	-1, -2, -3, -4, -5, -100, 0, 1, 1.5, -1.5, 2.5, 3, 4, 5, 100,
	NaN, Infinity, -Infinity, 2147483648, -2147483649, 9007199254740994, 1e300, -1e300,
];

for (const at of OFFSETS) {
	const first = cell(() => `${hay.indexOf(2, at)}`);
	const last = cell(() => `${hay.lastIndexOf(2, at)}`);
	const has = cell(() => `${hay.includes(1, at)}`);
	const none = cell(() => `${empty.indexOf(0, at)} ${empty.lastIndexOf(0, at)} ${empty.includes(0, at)}`);
	console.log(`number offset ${at}: indexOf(2)=${first} lastIndexOf(2)=${last} includes(1)=${has} empty=${none}`);
}

const bytes = Buffer.fromArray([1, 2, 3, 2, 255, 0]);
const VALUES: number[] = [2, 258, -254, 2.7, -1, -0.5, NaN, Infinity, -Infinity, 1e300, 4294967298, 9007199254740996];
for (const value of VALUES) {
	const first = cell(() => `${bytes.indexOf(value, 0)}`);
	const last = cell(() => `${bytes.lastIndexOf(value, 5)}`);
	const has = cell(() => `${bytes.includes(value, 0)}`);
	console.log(`number value ${value}: indexOf=${first} lastIndexOf=${last} includes=${has}`);
}

const k1: int32 = -1;
const k2: int32 = -2;
const k3: int32 = -3;
const k4: int32 = -4;
console.log(`int32 offset: ${hay.indexOf(2, k1)} ${hay.indexOf(2, k3)} ${hay.lastIndexOf(2, k2)} ${hay.lastIndexOf(2, k4)} ${hay.includes(1, k2)} ${hay.includes(2, k1)}`);
console.log(`literal offset: ${hay.indexOf(2, -1)} ${hay.indexOf(2, -3)} ${hay.lastIndexOf(2, -2)} ${hay.lastIndexOf(2, -4)} ${hay.includes(1, -2)} ${hay.includes(2, -1)}`);
console.log(`default offset: ${hay.indexOf(2)} ${hay.includes(3)} ${hay.includes(9)}`);

const NEEDLES: number[][] = [[2, 3], [2], [], [1, 2, 3, 2, 1], [3, 2]];
const BUFFER_OFFSETS: number[] = [-1, -2, -3, -5, -100, 0, 1, 1.5, 3, 4, 5, NaN, Infinity, -Infinity, 1e300];
for (const shape of NEEDLES) {
	const needle = Buffer.fromArray(shape);
	for (const at of BUFFER_OFFSETS) {
		const first = cell(() => `${hay.indexOfBuffer(needle, at)}`);
		const last = cell(() => `${hay.lastIndexOfBuffer(needle, at)}`);
		const has = cell(() => `${hay.includesBuffer(needle, at)}`);
		const none = cell(() => `${empty.indexOfBuffer(needle, at)} ${empty.lastIndexOfBuffer(needle, at)}`);
		console.log(`buffer [${shape.join(",")}] offset ${at}: indexOf=${first} lastIndexOf=${last} includes=${has} empty=${none}`);
	}
}
