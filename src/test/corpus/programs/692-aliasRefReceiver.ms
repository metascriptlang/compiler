// @stdout: 2 1 | b 1 | 3 3 | 2 1
type Brand<T> = T;
type Nested<T> = Brand<Brand<T>>;

function popNum(xs: Brand<number[]>): number {
	return xs.pop();
}

function popStr(xs: Brand<string[]>): string {
	return xs.pop();
}

function pushLen(xs: Nested<number[]>): number {
	xs.push(3);
	return xs.length;
}

function popDeep(xs: Nested<number[]>): number {
	const last = xs.pop();
	return last;
}

const a: number[] = [1, 2];
const s: string[] = ["a", "b"];
const b: number[] = [1, 2];
const c: number[] = [1, 2];
const first = popNum(a);
console.log(`${first} ${a.length} | ${popStr(s)} ${s.length} | ${pushLen(b)} ${b.length} | ${popDeep(c)} ${c.length}`);
