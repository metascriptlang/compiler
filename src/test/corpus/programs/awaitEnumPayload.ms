// @stdout: async 1
// @stdout: nested 2
// @stdout: nullable value 2
// @stdout: nullable null true
// @stdout: uint8 200
// @stdout: actor sync true true
// @stdout: actor awaits true true
// @stdout: actor nullable 1 true
// @exit: 0
// note: an awaited Promise of an enum, of a nullable enum and an actor CALL answering an enum read the payload as the enum's storage integer; the await used to assign the future's void* to the enum on C. The uint8 line is the one-byte payload axis
enum Color {
	Red,
	Green,
	Blue,
}
enum Answer {
	Yes,
	No,
}

async function paint(c: Color): Promise<Color> {
	return c;
}
async function repaint(c: Color): Promise<Color> {
	return await paint(c);
}
async function maybe(c: Color, none: boolean): Promise<Color | null> {
	if (none) return null;
	return c;
}
async function byte(n: uint8): Promise<uint8> {
	return n;
}

actor Box {
	ask(n: int32): Answer {
		return n > 0 ? Answer.Yes : Answer.No;
	}
	lateAsk(n: int32): Answer {
		await sleepAsync(1);
		return n > 0 ? Answer.Yes : Answer.No;
	}
	maybeAsk(n: int32): Answer | null {
		return n > 0 ? Answer.No : null;
	}
}

async function run(): Promise<void> {
	console.log(`async ${(await paint(Color.Green)) as int32}`);
	console.log(`nested ${(await repaint(Color.Blue)) as int32}`);
	const v = await maybe(Color.Blue, false);
	console.log(`nullable value ${v as Color as int32}`);
	const n = await maybe(Color.Blue, true);
	console.log(`nullable null ${n == null}`);
	console.log(`uint8 ${(await byte(200)) as int32}`);
	const box = new Box();
	const a = await box.ask(1);
	const b = await box.ask(0);
	console.log(`actor sync ${a == Answer.Yes} ${b == Answer.No}`);
	const c = await box.lateAsk(1);
	const d = await box.lateAsk(0);
	console.log(`actor awaits ${c == Answer.Yes} ${d == Answer.No}`);
	const m = await box.maybeAsk(1);
	const z = await box.maybeAsk(0);
	console.log(`actor nullable ${m as Answer as int32} ${z == null}`);
}
await run();
