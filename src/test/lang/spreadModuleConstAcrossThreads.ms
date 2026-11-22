interface SpreadRec {
	name: string;
	oid: uint8[];
}

const spreadShared: Readonly<SpreadRec> = { name: "p384", oid: [0x2b, 0x81, 0x04, 0x00, 0x22] };
const spreadBytes: Readonly<uint8[]> = [0x2b, 0x81, 0x04, 0x00, 0x22];
const spreadNames: Readonly<string[]> = ["alpha", "beta", "gamma", "delta", "epsilon"];

function spinField(rounds: int32): int32 {
	let bad = 0;
	for (let i = 0; i < rounds; i++) {
		const copy = [...spreadShared.oid];
		if (copy.length != 5 || copy[0] != 0x2b || copy[4] != 0x22) bad += 1;
	}
	return bad;
}

function spinBytes(rounds: int32): int32 {
	let bad = 0;
	for (let i = 0; i < rounds; i++) {
		const copy = [...spreadBytes];
		if (copy.length != 5 || copy[0] != 0x2b || copy[4] != 0x22) bad += 1;
	}
	return bad;
}

function spinNames(rounds: int32): int32 {
	let bad = 0;
	for (let i = 0; i < rounds; i++) {
		const copy = [...spreadNames];
		if (copy.length != 5 || copy[0] != "alpha" || copy[4] != "epsilon") bad += 1;
	}
	return bad;
}

test "spreadModuleConstAcrossThreads: a field of a Readonly record const spreads the same on every thread" {
	const a = spawn((): int32 => spinField(3000000));
	const b = spawn((): int32 => spinField(3000000));
	const main = spinField(3000000);
	assert (await a) + (await b) + main == 0;
}

test "spreadModuleConstAcrossThreads: a Readonly byte array const spreads the same on every thread" {
	const a = spawn((): int32 => spinBytes(3000000));
	const b = spawn((): int32 => spinBytes(3000000));
	const main = spinBytes(3000000);
	assert (await a) + (await b) + main == 0;
}

test "spreadModuleConstAcrossThreads: a Readonly string array const spreads the same on every thread" {
	const a = spawn((): int32 => spinNames(3000000));
	const b = spawn((): int32 => spinNames(3000000));
	const main = spinNames(3000000);
	assert (await a) + (await b) + main == 0;
}
