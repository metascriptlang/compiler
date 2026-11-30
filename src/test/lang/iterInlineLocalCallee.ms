function* gen(): Iterator<int32> { yield 1; yield 2; }

function sum(it: Iterator<int32>): int32 {
	let s = 0;
	for (const x of it) s += x;
	return s;
}

function localNamedLikeConsumer(): int32 {
	const sum = (): int32 => 7;
	return sum();
}

function localNamedLikeGenerator(): int32 {
	const gen = (): int32 => 8;
	return gen();
}

function parameterNamedLikeGenerator(gen: () => int32): int32 {
	return gen();
}

function parameterNamedLikeConsumer(sum: (n: int32) => int32): int32 {
	return sum(4);
}

test "iterInlineLocalCallee: a local arrow named like a consumer or generator is an ordinary closure call" {
	let s = 0;
	for (const x of gen()) s += x;
	assert s == 3;
	assert sum(gen()) == 3;
	assert localNamedLikeConsumer() == 7;
	assert localNamedLikeGenerator() == 8;
}

test "iterInlineLocalCallee: a parameter named like a consumer or generator is an ordinary closure call" {
	assert parameterNamedLikeGenerator((): int32 => 9) == 9;
	assert parameterNamedLikeConsumer((n: int32): int32 => n + 1) == 5;
	assert sum(gen()) == 3;
}
