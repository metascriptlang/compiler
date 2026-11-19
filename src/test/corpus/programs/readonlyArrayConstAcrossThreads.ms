// @stdout: true true true 3
// @stdout: 8 true
// @stdout: done
// note: a `readonly T[]` module const whose elements are values (numbers, enum members, strings) is as immutable as `Readonly<T[]>`: a spawned thunk reads it by index and by for-of, actors store it and compare it by identity, every count goes through the Ro flavor, so the SAN ledger stays balanced.
enum Kind { A, B, C }
const NUMS: readonly int32[] = [1, 2];
const KINDS: readonly Kind[] = [Kind.A, Kind.C];
const NAMES: readonly string[] = ["alpha", "beta", "gamma"];

function knownNum(name: string): boolean {
	let found = false;
	for (const k of NUMS) { found = found || String(k) == name; }
	return found;
}
function knownKind(kind: Kind): boolean {
	for (const k of KINDS) { if (k == kind) return true; }
	return false;
}

actor Holder {
	names: readonly string[] | null = null;
	keep(): void { this.names = NAMES; }
	same(): boolean { return this.names === NAMES; }
}

async function main(): Promise<void> {
	const a = spawn((): boolean => knownNum("2"));
	const b = spawn((): boolean => knownKind(Kind.C) && !knownKind(Kind.B));
	const c = spawn((): boolean => NUMS[0] == 1 && NAMES[1] == "beta");
	const d = spawn((): int32 => NAMES.length);
	console.log(await a, await b, await c, await d);
	const holders: Holder[] = [];
	for (let i = 0; i < 8; i += 1) holders.push(new Holder());
	for (const h of holders) h.keep();
	let same = 0;
	for (const h of holders) { if (await h.same()) same += 1; }
	const e = spawn((): string => NAMES[2]);
	console.log(same, (await e) == "gamma");
}
await main();
console.log("done");
