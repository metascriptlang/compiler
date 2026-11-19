when (js) {
	extern function jsLater(n: int32): Promise<int32> from "Promise.resolve(# * 2)";
	extern function jsText(s: string): Promise<string>
		from "new Promise((done) => setTimeout(() => done(# + '!'), 1))";
	extern function jsNothing(): Promise<void> from "Promise.resolve()";
	extern function jsMaybeText(n: int32): Promise<string | null>
		from "Promise.resolve(# > 0 ? 'some' : null)";
	extern function jsMaybeWide(n: int32): Promise<int64 | null>
		from "Promise.resolve(# > 0 ? 9007199254740993n : null)";
	extern function jsPlain(n: int32): Promise<int32> from "(# + 1)";
	extern function jsReject(label: string): Promise<int32>
		from "Promise.reject(globalThis.jsAwaitLast = new RangeError('bad ' + #))";
	extern function jsThrow(label: string): Promise<int32>
		from "(() => { throw new Error('sync ' + #); })()";
}

@wasm
export async function doubled(n: int32): Promise<int32> {
	const once = await jsLater(n);
	return await jsLater(once);
}

@wasm
export async function described(s: string): Promise<string> {
	await jsNothing();
	const text = await jsText(s);
	const some = await jsMaybeText(1);
	const none = await jsMaybeText(0);
	const wide = await jsMaybeWide(1);
	const narrow = await jsMaybeWide(0);
	const plain = await jsPlain(4);
	const shown = wide == null ? "none" : `${wide}`;
	const hidden = narrow == null ? "none" : `${narrow}`;
	return `${text} ${some ?? "none"} ${none ?? "none"} ${shown} ${hidden} ${plain}`;
}

@wasm
export async function recovered(label: string): Promise<string> {
	try {
		return `ok ${await jsReject(label)}`;
	} catch (e) {
		return `caught [${e.message}]`;
	}
}

@wasm
export async function failing(label: string): Promise<int32> {
	return (await jsReject(label)) + 1;
}

@wasm
export async function syncThrow(label: string): Promise<string> {
	let where = "at the call";
	try {
		const pending = jsThrow(label);
		where = "at the await";
		return `no throw ${await pending}`;
	} catch (e) {
		return `threw ${where} [${e.message}]`;
	}
}

@wasm
export async function together(n: int32): Promise<int32> {
	const both = await Promise.all([jsLater(n), jsLater(n + 1)]);
	return both[0] + both[1];
}
