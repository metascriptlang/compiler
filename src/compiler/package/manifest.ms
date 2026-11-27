import { exists, readFile, writeFile, join } from "std/fs";
import { jsonString, stringify } from "std/core/json";
import { tmpDir } from "../../utils/path";
import { LineIndex } from "../../utils/sourceLines";
import { Node, NodeKind, ObjectLiteralData, ProgramData, ImportDeclData } from "../../ast/node";
import { lex } from "../../lexer/lexer";
import { TokenKind } from "../../lexer/token";
import {
	PackageSection, DepsSection, loadBuildConfig, parseBuildProgram, settingsObject, exportsNodes,
} from "../buildConfig";

export function readManifest(buildPath: string): { package: PackageSection, deps: DepsSection, devDeps: DepsSection, valid: boolean } {
	const cfg = loadBuildConfig(buildPath, false);
	return { package: cfg.package, deps: cfg.deps, devDeps: cfg.devDeps, valid: cfg.valid };
}

// --- String helpers ---

function findClosingBrace(content: string, openPos: int32): int32 {
	let depth = 0;
	let i = openPos;
	while (i < content.length) {
		if (content.charAt(i) == "{") depth = depth + 1;
		if (content.charAt(i) == "}") {
			depth = depth - 1;
			if (depth == 0) return i;
		}
		i = i + 1;
	}
	return -1;
}

export enum ManifestError {
	NoFile,
	Unreadable,
	NoBlockBrace,
	Unbalanced,
	InvalidConfig,
	NoConfigObject,
	ProjectBinding,
	NotFound,
	Write,
}

export function manifestErrorMessage(e: ManifestError): string {
	return match (e) {
		ManifestError.NoFile => "build.ms not found",
		ManifestError.Unreadable => "build.ms is empty or unreadable",
		ManifestError.NoBlockBrace => "the dependency block has no opening brace",
		ManifestError.Unbalanced => "the dependency block has no closing brace",
		ManifestError.InvalidConfig => "build.ms could not be parsed",
		ManifestError.NoConfigObject => "build.ms has no literal project settings",
		ManifestError.ProjectBinding => "declare project({...}) in build.ms before adding dependencies; 'project' already appears in this file",
		ManifestError.NotFound => "dependency not found in build.ms",
		ManifestError.Write => "failed to write build.ms",
	};
}

function loadManifest(buildPath: string): Result<string, ManifestError> {
	if (!exists(buildPath)) return Result.err(ManifestError.NoFile);
	const content = readFile(buildPath);
	if (!content.ok || content.value == "") return Result.err(ManifestError.Unreadable);
	return Result.ok(content.value);
}

function saveManifest(buildPath: string, content: string): Result<void, ManifestError> {
	if (!writeFile(buildPath, content).ok) return Result.err(ManifestError.Write);
	return Result.ok(null);
}

function hasProjectImport(program: Node): boolean {
	for (const stmt of (program.data as ProgramData).programStmts) {
		if (stmt.kind != NodeKind.ImportDecl) continue;
		const decl = stmt.data as ImportDeclData;
		if (decl.importSource != "std/build") continue;
		for (let i: int32 = 0; i < decl.importNames.length; i += 1) {
			const alias = decl.importAliases[i];
			if (decl.importNames[i] == "project" && (alias == "" || alias == "project")) return true;
		}
	}
	return false;
}

function editText(content: string, from: int32, to: int32, value: string): string {
	return content.byteSlice(0, from) + value + content.byteSlice(to, content.byteLength);
}

export function addDepToManifest(
	buildPath: string,
	name: string,
	version: string,
	scope: string,
): Result<void, ManifestError> {
	const content = try loadManifest(buildPath);
	const parsed = parseBuildProgram(content);
	if (!parsed.ok) return Result.err(ManifestError.InvalidConfig);
	const config = settingsObject(parsed.value);
	const literal = stringify(jsonString(version));
	const entry = `${stringify(jsonString(name))}: ${literal}`;
	const section = `${scope}: {\n\t\t${entry},\n\t}`;
	if (config == null) {
		if (!exportsNodes(parsed.value)) return Result.err(ManifestError.NoConfigObject);
		const hasImport = hasProjectImport(parsed.value);
		if (!hasImport) {
			const tokens = lex(content);
			if (!tokens.ok) return Result.err(ManifestError.InvalidConfig);
			if (tokens.value.some((tok) => tok.kind == TokenKind.Ident && tok.value == "project")) {
				return Result.err(ManifestError.ProjectBinding);
			}
		}
		const declaration = `project({\n\t${section},\n});\n`;
		const prefix = hasImport ? "" : 'import { project } from "std/build";\n';
		return saveManifest(buildPath, prefix + declaration + content);
	}

	const lines = LineIndex.build(content);
	const fields = config.data as ObjectLiteralData;
	const at = fields.keys.indexOf(scope);
	const block = at < 0 ? config : fields.properties[at];
	if (block.kind != NodeKind.ObjectLiteral) return Result.err(ManifestError.NoBlockBrace);
	if (at >= 0) {
		const deps = block.data as ObjectLiteralData;
		const found = deps.keys.indexOf(name);
		if (found >= 0) {
			const value = deps.properties[found];
			if (value.kind != NodeKind.StringLiteral || value.location.endLine == 0) {
				return Result.err(ManifestError.InvalidConfig);
			}
			const loc = value.location;
			const from = lines.lineStart(loc.line) + loc.column - 1;
			const to = lines.lineStart(loc.endLine) + loc.endColumn - 1;
			return saveManifest(buildPath, editText(content, from, to, literal));
		}
	}
	const insert = lines.lineStart(block.location.line) + block.location.column;
	const added = at < 0 ? `\n\t${section},\n\t` : `\n\t\t${entry},\n\t\t`;
	return saveManifest(buildPath, editText(content, insert, insert, added));
}

function isBlank(c: string): boolean {
	return c == " " || c == "\t" || c == "\n" || c == "\r";
}

// The end of the `"name": "version"` entry that starts at `start`, with its comma and the blanks
// after it; -1 when the quoted name there is not a key with a string value.
function depEntryEnd(content: string, start: int32, quotedLength: int32, close: int32): int32 {
	let i = start + quotedLength;
	while (i < close && isBlank(content.charAt(i))) i = i + 1;
	if (i >= close || content.charAt(i) != ":") return -1;
	i = i + 1;
	while (i < close && isBlank(content.charAt(i))) i = i + 1;
	if (i >= close || content.charAt(i) != "\"") return -1;
	i = i + 1;
	while (i < close && content.charAt(i) != "\"") i = i + 1;
	if (i >= close) return -1;
	i = i + 1;
	while (i < close && (content.charAt(i) == " " || content.charAt(i) == "\t")) i = i + 1;
	if (i < close && content.charAt(i) == ",") i = i + 1;
	while (i < close && (content.charAt(i) == " " || content.charAt(i) == "\t")) i = i + 1;
	return i;
}

// Remove the entry from the text; its whole line goes when nothing else is on it.
function cutDepEntry(content: string, start: int32, end: int32): string {
	let lineStart = start;
	while (lineStart > 0 && (content.charAt(lineStart - 1) == " " || content.charAt(lineStart - 1) == "\t")) lineStart = lineStart - 1;
	const aloneBefore = lineStart == 0 || content.charAt(lineStart - 1) == "\n";
	const aloneAfter = end >= content.length || content.charAt(end) == "\n" || content.charAt(end) == "\r";
	if (aloneBefore && aloneAfter) {
		let lineEnd = end;
		while (lineEnd < content.length && content.charAt(lineEnd) != "\n") lineEnd = lineEnd + 1;
		return content.slice(0, lineStart) + content.slice(lineEnd + 1, content.length);
	}
	return content.slice(0, start) + content.slice(end, content.length);
}

export function removeDepFromManifest(
	buildPath: string,
	name: string,
): Result<void, ManifestError> {
	const content = try loadManifest(buildPath);
	const quotedName = "\"" + name + "\"";

	for (const scope of ["deps:", "devDeps:"]) {
		const blockStart = content.indexOf(scope);
		if (blockStart < 0) continue;
		let bracePos = blockStart + scope.length;
		while (bracePos < content.length && content.charAt(bracePos) != "{") bracePos = bracePos + 1;
		if (bracePos >= content.length) return Result.err(ManifestError.NoBlockBrace);
		const closeBrace = findClosingBrace(content, bracePos);
		if (closeBrace < 0) return Result.err(ManifestError.Unbalanced);

		let at = content.indexOf(quotedName, bracePos);
		while (at >= 0 && at < closeBrace) {
			const end = depEntryEnd(content, at, quotedName.length, closeBrace);
			if (end >= 0) return saveManifest(buildPath, cutDepEntry(content, at, end));
			at = content.indexOf(quotedName, at + quotedName.length);
		}
	}
	return Result.err(ManifestError.NotFound);
}

// --- Tests ---

test "addDepToManifest creates deps block" {
	const path = join(tmpDir(), "test-manifest-add.ms");
	writeFile(path, "const config = {\n\tentry: \"./src/index\",\n};\n\nexport default config;\n");
	assert addDepToManifest(path, "cool-json", "1.2.3", "deps").ok;
	const content = try readFile(path) catch "";
	assert content.contains("\"cool-json\": \"1.2.3\"");
	assert content.contains("deps:");
}

test "addDepToManifest adds to existing block" {
	const path = join(tmpDir(), "test-manifest-add2.ms");
	writeFile(path, "const config = {\n\tdeps: {\n\t\t\"foo\": \"1.0.0\",\n\t},\n};\n\nexport default config;\n");
	assert addDepToManifest(path, "bar", "2.0.0", "deps").ok;
	const content = try readFile(path) catch "";
	assert content.contains("\"bar\": \"2.0.0\"");
	assert content.contains("\"foo\": \"1.0.0\"");
}

test "addDepToManifest updates existing dep" {
	const path = join(tmpDir(), "test-manifest-add3.ms");
	writeFile(path, "const config = {\n\tdeps: {\n\t\t\"foo\": \"1.0.0\",\n\t},\n};\n\nexport default config;\n");
	assert addDepToManifest(path, "foo", "2.0.0", "deps").ok;
	const content = try readFile(path) catch "";
	assert content.contains("\"foo\": \"2.0.0\"");
	assert !content.contains("1.0.0");
}

test "removeDepFromManifest removes dep" {
	const path = join(tmpDir(), "test-manifest-rm.ms");
	writeFile(path, "const config = {\n\tdeps: {\n\t\t\"foo\": \"1.0.0\",\n\t\t\"bar\": \"2.0.0\",\n\t},\n};\n\nexport default config;\n");
	assert removeDepFromManifest(path, "foo").ok;
	const content = try readFile(path) catch "";
	assert !content.contains("\"foo\"");
	assert content.contains("\"bar\": \"2.0.0\"");
}

function addError(content: string): ManifestError {
	const path = join(tmpDir(), "test-manifest-err.ms");
	writeFile(path, content);
	const r = addDepToManifest(path, "foo", "1.0.0", "deps");
	if (r.ok) return ManifestError.Write;
	return r.error;
}

test "a manifest edit says why it could not be made" {
	const missing = addDepToManifest("/nonexistent/build.ms", "foo", "1.0.0", "deps");
	assert !missing.ok;
	if (!missing.ok) assert missing.error == ManifestError.NoFile;
	assert addError("export default { deps: 1 };") == ManifestError.NoBlockBrace;
	assert addError("const config = {\n\tdeps: {\n") == ManifestError.InvalidConfig;
	assert addError("export default config;\n") == ManifestError.NoConfigObject;
}

test "removing a dependency leaves the package name and its neighbours on the same line" {
	const path = join(tmpDir(), "test-manifest-rm-inline.ms");
	writeFile(path, "const config = { package: { name: \"a\", version: \"1.0.0\" }, deps: { \"a\": \"1\", \"b\": \"2\" } };\n" +
		"export default config;\n");
	assert removeDepFromManifest(path, "a").ok;
	const content = try readFile(path) catch "";
	assert content.includes("name: \"a\"");
	assert !content.includes("\"a\": \"1\"");
	assert content.includes("\"b\": \"2\"");
}

test "removing a dependency named like a value leaves the value alone" {
	const path = join(tmpDir(), "test-manifest-rm-value.ms");
	writeFile(path, "const config = {\n\tdeps: {\n\t\t\"x\": \"1\",\n\t},\n\tdevDeps: {\n\t\t\"foo\": \"2\",\n\t},\n};\n" +
		"export default config;\n");
	assert removeDepFromManifest(path, "foo").ok;
	const content = try readFile(path) catch "";
	assert content.includes("\"x\": \"1\"");
	assert !content.includes("foo");
}

test "removing a dependency that is not declared is NotFound" {
	const path = join(tmpDir(), "test-manifest-rm-missing.ms");
	writeFile(path, "const config = {\n\tdeps: {\n\t\t\"foo\": \"1.0.0\",\n\t},\n};\n" +
		"\nexport default config;\n");
	const r = removeDepFromManifest(path, "bar");
	assert !r.ok;
	if (!r.ok) assert r.error == ManifestError.NotFound;
}
