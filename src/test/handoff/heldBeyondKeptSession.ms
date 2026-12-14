// A session that keeps a module's check replays the types that check accepted behind an interface into the
// next build's fresh tables, so a module checked again classifies the interface with every implementer.
import { platform } from "std/process";
import { checkModuleGraph, createCheckSession, CheckSession } from "../../checker/orchestrator";
import { GcMode } from "../../checker/context";
import { hostTargetInfo, heldBeyond, resetHeldBeyond, unwrapRef } from "../../checker/types";
import { lookupSymbol } from "../../checker/symbol";
import { MapEntry, createMapProvider, loadModuleGraph } from "../../module/loader";
import { resetBuildState } from "../../compiler/buildSession";
import { BUILD_STOPPED } from "../../compiler/io";

const LINK = "export interface Holder { id: int32; }\nexport class Box { id: int32 = 0; other: Holder | null = null; }\nexport function pair(): Box {\n\tconst a = new Box();\n\tconst b = new Box();\n\ta.other = b;\n\tb.other = a;\n\treturn a;\n}\n";
const MAIN = (n: int32): string => `import { pair } from "./link";\nconst p = pair();\np.id = ${n};\n`;

function check(session: CheckSession, link: string, n: int32): void {
	resetHeldBeyond();
	const entries: MapEntry[] = [{ entryPath: "/h/link.ms", entrySource: link }, { entryPath: "/h/main.ms", entrySource: MAIN(n) }];
	const graph = loadModuleGraph("/h/main.ms", createMapProvider(entries));
	checkModuleGraph(graph, "", ".cms", platform, hostTargetInfo(), GcMode.Drc, null, session);
}

function heldBehindHolder(session: CheckSession): string {
	const ctx = session.checks.get("/h/link.ms");
	const sym = ctx != null ? lookupSymbol(ctx.table, "Holder") : null;
	if (sym == null || sym.symbolType == null) return "no Holder";
	return heldBeyond(unwrapRef(sym.symbolType)).map((t): string => t.typeName).join(",");
}

test "a module checked once keeps the types it accepted behind an interface for the next build" {
	resetBuildState();
	const session = createCheckSession(true);
	check(session, LINK, 1);
	assert heldBehindHolder(session) == "Box", heldBehindHolder(session);
	check(session, LINK, 2);
	assert !session.rechecked.has("/h/link.ms");
	assert heldBehindHolder(session) == "Box", heldBehindHolder(session);
	assert session.heldChanged == "", session.heldChanged;
}

test "a module checked again that accepts other types behind an interface marks the session's lowering stale" {
	resetBuildState();
	const session = createCheckSession(true);
	check(session, LINK, 1);
	check(session, LINK.replace("\tb.other = a;\n", ""), 1);
	assert session.heldChanged == "", session.heldChanged;
	check(session, LINK.replace("\ta.other = b;\n\tb.other = a;\n", ""), 1);
	assert session.heldChanged == "/h/link.ms", session.heldChanged;
}

test "a build stopped after a module was checked again leaves that module and its changed notes to the next build" {
	resetBuildState();
	const session = createCheckSession(true);
	check(session, LINK, 1);
	const unlinked = LINK.replace("\ta.other = b;\n\tb.other = a;\n", "");
	session.stopRequested = (): boolean => session.rechecked.has("/h/link.ms");
	let ended = "";
	try {
		check(session, unlinked, 1);
	} catch (e) {
		ended = e.message;
	}
	session.stopRequested = null;
	assert ended == BUILD_STOPPED, ended;
	check(session, unlinked, 1);
	assert session.rechecked.has("/h/link.ms");
	assert session.heldChanged == "/h/link.ms", session.heldChanged;
}
