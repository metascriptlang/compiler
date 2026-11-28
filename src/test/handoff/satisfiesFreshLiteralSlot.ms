// A fresh `{…} satisfies T` written where a writable T is asked for has no other name, so it is built as T;
// the named value, which a write through T could change, is refused.
import { hasError, strictErrorCount, READONLY_PARAM, ITEM_VALUE } from "./helpers";

const SLOT = "type Mode = \"dev\" | \"prod\";\ninterface Config { mode: Mode; port: number }\n";

test "satisfiesFreshLiteralSlot: a fresh literal meets a writable T in a declaration, an assignment and a return" {
	const source = SLOT +
		"const c: Config = { mode: \"dev\", port: 80 } satisfies Config;\n" +
		"let l: Config = { mode: \"dev\", port: 1 };\n" +
		"l = { mode: \"dev\", port: 2 } satisfies Config;\n" +
		"l.mode = \"prod\";\n" +
		"function mk(): Config { return { mode: \"dev\", port: 80 } satisfies Config; }\n" +
		"console.log(c.mode, l.mode, mk().mode);";
	assert strictErrorCount(source) == 0;
}

test "satisfiesFreshLiteralSlot: a fresh literal meets a writable T as an argument and as a member of an outer literal" {
	const source = SLOT +
		"interface Wrap { cfg: Config }\n" +
		"function start(c: Config): string { return c.mode; }\n" +
		"const w: Wrap = { cfg: { mode: \"dev\", port: 1 } satisfies Config };\n" +
		"console.log(start({ mode: \"dev\", port: 80 } satisfies Config), w.cfg.mode);";
	assert strictErrorCount(source) == 0;
}

test "satisfiesFreshLiteralSlot: a fresh literal meets Config[] and Config | null slots" {
	const source = SLOT +
		"const a: Config[] = [{ mode: \"dev\", port: 1 } satisfies Config];\n" +
		"const n: Config | null = { mode: \"dev\", port: 1 } satisfies Config;\n" +
		"console.log(a.length, n != null);";
	assert strictErrorCount(source) == 0;
}

test "satisfiesFreshLiteralSlot: the named value is refused where a writable T is asked for" {
	const named = SLOT +
		"function start(c: Config): string { return c.mode; }\n" +
		"const cfg = { mode: \"dev\", port: 80 } satisfies Config;\n" +
		"start(cfg);";
	assert hasError(named, READONLY_PARAM + "Config>");
}

test "satisfiesFreshLiteralSlot: `as const` named value is refused where a writable T is asked for" {
	assert hasError(SLOT + "function start(c: Config): string { return c.mode; }\nconst g = { mode: \"dev\", port: 80 } as const satisfies Config;\nstart(g);", READONLY_PARAM + "Config>");
}

test "satisfiesFreshLiteralSlot: the named value keeps its narrow read, reaches Readonly<T> and is copied into a writable T" {
	const kept = SLOT +
		"function startR(c: Readonly<Config>): string { return c.mode; }\n" +
		"const cfg = { mode: \"dev\", port: 80 } satisfies Config;\n" +
		"const k: \"dev\" = cfg.mode;\n" +
		"const copy: Config = { ...cfg };\n" +
		"function id<T>(x: T): T { return x; }\n" +
		"const m: \"dev\" = id({ mode: \"dev\", port: 1 } satisfies Config).mode;\n" +
		"console.log(startR(cfg), k, copy.mode, m);";
	assert strictErrorCount(kept) == 0;
}

test "satisfiesFreshLiteralSlot: a fresh literal with a held member still meets a writable T" {
	const source = ITEM_VALUE +
		"function take(x: Item): void { x.id = \"s\"; }\n" +
		"const w: Item = { id: 7, label: \"x\" } satisfies Item;\n" +
		"take({ id: 7, label: \"x\" } satisfies Item);\n" +
		"function give(): Item { return { id: 7, label: null } satisfies Item; }\n" +
		"console.log(w.id, give().id);";
	assert strictErrorCount(source) == 0;
}
