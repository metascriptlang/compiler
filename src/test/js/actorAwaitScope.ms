// E2E JS: every routine with an await captures the scope it starts in, leaves it as the await
// suspends and re-enters it on resume (ULTRALOCK A4), without changing what the await awaits.
// Corpus sibling: src/test/corpus/programs/actorLendAfterAnAwaitHoldsLikeBefore.ms runs it on every lane.

import { compileProjectToJSWithStd, MapEntry } from "../helpers";

function emitScoped(src: string): string {
	const entries: MapEntry[] = [{ entryPath: "test/actorAwaitScope.ms", entrySource: src }];
	return compileProjectToJSWithStd(entries, "test/actorAwaitScope.ms");
}

test "E2E JS: an await keeps its own operand, so it takes the ticks it always took" {
	const js = emitScoped(`
actor A { run(): int32 { await Promise.resolve(0); return 1; } }
async function plain(): Promise<int32> { await Promise.resolve(0); return 1; }
const a = new A();
console.log(\`\${await a.run()} \${await plain()}\`);
`);
	assert js.indexOf("ERROR", 0) < 0;
	assert js.contains("await msScopeOut");
	assert !js.contains(".then((x) =>");
	assert js.contains("msScopeEnd");
}

test "E2E JS: a program with no actor emits no scope calls" {
	const js = emitScoped(`
async function plain(): Promise<int32> { await Promise.resolve(0); return 1; }
console.log(\`\${await plain()}\`);
`);
	assert js.indexOf("ERROR", 0) < 0;
	assert !js.contains("msScope");
}

test "E2E JS: a plain async function, not only an actor method, captures the scope" {
	const js = emitScoped(`
actor Idle { ping(): int32 { return 1; } }
async function plain(): Promise<int32> { await Promise.resolve(0); return 1; }
console.log(\`\${await plain()}\`);
`);
	assert js.indexOf("ERROR", 0) < 0;
	assert js.contains("msScopeCapture");
	assert js.contains("msScopeIn");
}

test "E2E JS: a catch block re-enters the scope" {
	const js = emitScoped(`
actor Idle { ping(): int32 { return 1; } }
async function guarded(): Promise<int32> {
	try { await Promise.reject(new Error("no")); } catch (e) { return 2; }
	return 1;
}
console.log(\`\${await guarded()}\`);
`);
	assert js.indexOf("ERROR", 0) < 0;
	assert js.contains("catch");
	assert js.contains("msScopeBack");
}

test "E2E JS: a then handler is stamped with the scope it is registered in" {
	const js = emitScoped(`
actor Idle { ping(): int32 { return 1; } }
async function chained(): Promise<int32> { return await Promise.resolve(1).then((x: int32): int32 => x + 1); }
console.log(\`\${await chained()}\`);
`);
	assert js.indexOf("ERROR", 0) < 0;
	assert js.contains("msScopeStamp");
}

test "E2E JS: an async generator leaves the scope at a yield and re-enters when it resumes" {
	const js = emitScoped(`
async function* steps(): AsyncIterator<int32> { await sleepAsync(1); yield 1; await sleepAsync(1); yield 2; }
actor G { drive(): int32 { const it = steps(); const a = await it.next(); return 1; } }
const g = new G();
console.log(\`\${await g.drive()}\`);
`);
	assert js.indexOf("ERROR", 0) < 0;
	assert js.contains("yield msScopeOut");
	assert js.contains("msScopeIn");
}
