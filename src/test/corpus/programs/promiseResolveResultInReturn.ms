// @stdout: int true 3|bytes true 3|then true 3|err false boom|static true 7 4
// @exit: 0

function okInt(): Result<int32, string> { return Result.ok(3); }
function okBytes(): Result<uint8[], string> { return Result.ok([1, 2, 3]); }
function failed(): Result<int32, string> { return Result.err("boom"); }

function viaInt(): Promise<Result<int32, string>> { return Promise.resolve(okInt()); }
function viaBytes(): Promise<Result<uint8[], string>> { return Promise.resolve(okBytes()); }
function viaErr(): Promise<Result<int32, string>> { return Promise.resolve(failed()); }

class Key {
	static fromSeedSync<D extends Readonly<uint8[]>>(seed: D): Result<int32, string> {
		return Result.ok(seed.length + 3);
	}
	static fromSeed<D extends Readonly<uint8[]>>(seed: D): Promise<Result<int32, string>> {
		return Promise.resolve(Key.fromSeedSync(seed));
	}
}

async function main(): Promise<void> {
	const out: string[] = [];
	const a = await viaInt();
	out.push(`int ${a.ok} ${a.ok ? a.value : -1}`);
	const b = await viaBytes();
	out.push(`bytes ${b.ok} ${b.ok ? b.value.length : -1}`);
	await viaInt().then((r) => { out.push(`then ${r.ok} ${r.ok ? r.value : -1}`); });
	const e = await viaErr();
	out.push(`err ${e.ok} ${e.ok ? "" : e.error}`);
	const k = await Key.fromSeed([1, 2, 3, 4]);
	out.push(`static ${k.ok} ${k.ok ? k.value : -1} ${[1, 2, 3, 4].length}`);
	console.log(out.join("|"));
}

main();
