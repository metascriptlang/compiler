// Parser context - the define table a parse for a backend reads and a call's type argument

import { Node } from "../ast/node";
import { DefineTable, createDefineTable, definedValue, initDefines, retargetBackend } from "../compiler/defines";
import { platform, arch } from "std/process";

export function findCallTypeArg(node: Node): string {
	return node.typeArg;
}

// ===== Conditional-compilation defines =====

// The table a parse for `backend` reads: the compile's own when it was built for that backend; else that table
// retargeted; a table no build seeded (an in-process check) gives the host's debug build of `backend`, so a `when`
// in std picks the branch the module set it loads was written for.
export function definesForBackend(defines: DefineTable, backend: string): DefineTable {
	const seededBackend = definedValue(defines, "backend");
	if (seededBackend == backend) return defines;
	if (seededBackend != "") return retargetBackend(defines, backend);
	const t = createDefineTable();
	initDefines(t, backend, platform, arch, "drc", 0);
	return t;
}
