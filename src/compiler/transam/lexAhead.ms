// The lexes of modules an import walk will parse, run on the pool while the main thread parses the modules before them.

import { Token } from "../../lexer/token";
import { lex } from "../../lexer/lexer";

export class TaLexAhead {
	slots: HashMap<int32, int32> = new HashMap<int32, int32>();
	sources: string[] = [];
	lexes: Promise<Result<Token[], string>>[] = [];
	taken: boolean[] = [];
	pooled: int32 = 0;
}

export function createLexAhead(): TaLexAhead {
	return new TaLexAhead();
}

export function queueLex(store: TaLexAhead, fileId: int32, source: string): void {
	if (store.slots.has(fileId)) return;
	store.slots.set(fileId, store.lexes.length);
	store.sources.push(source);
	store.taken.push(false);
	store.lexes.push(spawn(() => lex(source)));
}

export function lexQueued(store: Readonly<TaLexAhead>, fileId: int32): boolean {
	return store.slots.has(fileId);
}

// The tokens of `source`: the pool's when it lexed this text for the file, else lexed here.
export function takeLex(store: TaLexAhead, fileId: int32, source: string): Result<Token[], string> {
	const slot = store.slots.get(fileId) ?? -1;
	if (slot < 0) return lex(source);
	store.slots.delete(fileId);
	store.taken[slot] = true;
	const lexed = await store.lexes[slot];
	if (store.sources[slot] != source) return lex(source);
	store.pooled += 1;
	return lexed;
}

export function settleLexAhead(store: TaLexAhead): void {
	for (let i = 0; i < store.lexes.length; i += 1) {
		if (!store.taken[i]) await store.lexes[i];
	}
	store.slots.clear();
	store.sources = [];
	store.lexes = [];
	store.taken = [];
}

function sameTokens(a: Token[], b: Token[]): string {
	if (a.length != b.length) return `${a.length} tokens against ${b.length}`;
	for (let i = 0; i < a.length; i += 1) {
		const x = a[i];
		const y = b[i];
		if (x.kind != y.kind || x.value != y.value || x.rawValue != y.rawValue || x.line != y.line || x.column != y.column || x.endLine != y.endLine || x.endColumn != y.endColumn) {
			return `token ${i}: '${x.value}' at ${x.line}:${x.column} against '${y.value}' at ${y.line}:${y.column}`;
		}
	}
	return "";
}

const LEX_SAMPLE = 'import { a } from "./a";\nwhen (backend == "c") {\n\texport const b: int32 = 1;\n}\nconst s = `x ${a + 1} y`;\nconst r = /a+b/g;\nconst el = <div class="k">{s}</div>;\n// note\nfunction f(x: int32 = 0x1F, ...rest: string[]): void {}\n';

test "a lex taken from the pool equals the lex of the same source on this thread" {
	const store = createLexAhead();
	queueLex(store, 7, LEX_SAMPLE);
	assert lexQueued(store, 7);
	const pooled = takeLex(store, 7, LEX_SAMPLE);
	const here = lex(LEX_SAMPLE);
	assert pooled.ok && here.ok;
	const differs = sameTokens(pooled.value, here.value);
	assert differs == "", differs;
	assert store.pooled == 1;
	settleLexAhead(store);
}

test "a lex queued for another text is not taken, and one no parse took is settled" {
	const store = createLexAhead();
	queueLex(store, 1, "const a = 1;");
	queueLex(store, 2, "const b = 2;");
	const lexed = takeLex(store, 1, "const a = 10;");
	assert lexed.ok && lexed.value[3].value == "10";
	assert store.pooled == 0;
	settleLexAhead(store);
	assert !lexQueued(store, 2) && store.lexes.length == 0;
}
