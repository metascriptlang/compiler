import { instanceHookRows, resetDeclarationTables } from "../../checker/instantiate";
import { createTransAmDb, dbSetFileText, dbSetStdPath, dbTypeCheck } from "../../compiler/transam/index";
import { resolveRuntimeDir } from "../../utils/path";
import { readFile } from "std/fs";

const pinBox = 'class PinBox<T> { value: T; constructor(value: T) { this.value = value; } }\nfunction onDestroy<T>(this box: PinBox<T>): void { }\n';
const heldInField = pinBox + 'struct PinHolder { box: PinBox<int32>; }\n';
const takenAsParameter = pinBox + 'function pinTake(box: PinBox<int32>): void { }\n';

function pinBoxHooksAfterCheck(preludeAddition: string, importer: string): string[] {
	resetDeclarationTables();
	const db = createTransAmDb();
	const std = resolveRuntimeDir() + "/std";
	dbSetStdPath(db, std);
	const shared = std + "/core/array/shared.ms";
	const original = readFile(shared);
	if (!original.ok) return ["std/core/array/shared.ms is unreadable"];
	dbSetFileText(db, shared, original.value + "\n" + preludeAddition);
	dbSetFileText(db, "/p/use.ms", importer);
	try {
		if (dbTypeCheck(db, "/p/use.ms") == null) return ["the importer was not checked"];
	} catch (e) {
		return ["threw: " + (e as Error).message];
	}
	const rows = instanceHookRows(db.dispatchRegistry.instantiation);
	const found: string[] = [];
	for (let i = 0; i < rows.owners.length; i += 1) {
		if (rows.owners[i].name == "PinBox") found.push(`${rows.syms[i].name} of ${rows.syms[i].modulePath}`);
	}
	return found;
}

const importer = 'import "std/core/array/shared";\nexport const x: int32 = 1;\n';

test "a prelude module whose struct field a throwaway pass resolves for its importer registers no instance hook" {
	const hooks = pinBoxHooksAfterCheck(heldInField, importer);
	assert hooks.length == 0, `registered: ${hooks.join(", ")}`;
}

test "a prelude module whose parameter a throwaway pass resolves for its importer registers no instance hook" {
	const hooks = pinBoxHooksAfterCheck(takenAsParameter, importer);
	assert hooks.length == 0, `registered: ${hooks.join(", ")}`;
}
