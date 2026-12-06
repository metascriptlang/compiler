// An array of owned nullable children and an array of plain nullable children are different types
// to the cycle classification, so the answer for one never depends on which was classified first.

import { compileToC } from "../helpers";
import { hostTargetInfo } from "../../checker/types";

const decls = "class N { kids: (Owned<N> | null)[] | null = null; }\n"
	+ "class G { defaults: (N | null)[] = []; }\n"
	+ "class P { items: (N | null)[] | null = null; }\n";
const ownedSite = "function owned(n: N, g: G): void { n.kids = g.defaults; }\n";
const plainSite = "function plain(p: P, g: G): void { p.items = g.defaults; }\n";

function borrowCopies(body: string): string {
	const r = compileToC(decls + body + "console.log(\"ok\");\n", hostTargetInfo(), false, false, true);
	if (!r.ok) return r.error;
	return r.value.split("\n").filter((line: string): boolean => line.contains("(dollarborrow_") && line.contains("Incref")).map((line: string): string => line.trim().split("(")[0]).join(",");
}

test "the borrow copy into an owned-element array is plain whichever site is classified first" {
	assert borrowCopies(ownedSite + plainSite) == "msIncref,msIncref", borrowCopies(ownedSite + plainSite);
	assert borrowCopies(plainSite + ownedSite) == "msIncref,msIncref", borrowCopies(plainSite + ownedSite);
}
