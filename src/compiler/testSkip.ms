import { canonicalModulePath } from "../module/loader";
import { System } from "../utils/system";

export interface ListedTest {
	path: string;
	name: string;
	line: int32;
	skipped: boolean;
}

export function parseListedTests(system: Readonly<System> | null, text: string): Result<ListedTest[], string> {
	const listed: ListedTest[] = [];
	const lines = text.split("\n");
	for (let i: int32 = 0; i < lines.length; i += 1) {
		const line = lines[i].trim();
		if (line == "" || line.startsWith("#")) continue;
		const at = line.indexOf(" > ");
		if (at <= 0 || at + 3 >= line.length) {
			return Result.err(`line ${i + 1}: expected '<path> > <test name>', got '${line}'`);
		}
		listed.push({
			path: canonicalModulePath(system, line.slice(0, at)),
			name: line.slice(at + 3, line.length),
			line: i + 1,
			skipped: false,
		});
	}
	return Result.ok(listed);
}

export function skipsListedTest(listed: ListedTest[], path: string, name: string): boolean {
	let found = false;
	for (const test of listed) {
		if (test.name != name || test.path != path) continue;
		test.skipped = true;
		found = true;
	}
	return found;
}

export function listedTestsReport(listed: ListedTest[], file: string): string[] {
	const unmatched: string[] = [];
	for (const test of listed) {
		if (!test.skipped) unmatched.push(`${file}:${test.line}: names no test of this run`);
	}
	const lines = [`skipped ${listed.length - unmatched.length} tests listed in ${file}`];
	for (const line of unmatched) lines.push(line);
	return lines;
}

export interface TestFilter {
	text: string;
	matched: boolean;
}

export function testFilters(texts: string[]): TestFilter[] {
	return texts.map((text: string): TestFilter => ({ text, matched: false }));
}

export function keepsFilteredTest(filters: TestFilter[], path: string, name: string): boolean {
	const qualified = `${path} > ${name}`;
	let found = false;
	for (const filter of filters) {
		if (!qualified.includes(filter.text)) continue;
		filter.matched = true;
		found = true;
	}
	return found;
}

export function unmatchedTestFilters(filters: TestFilter[]): string[] {
	const lines: string[] = [];
	for (const filter of filters) {
		if (!filter.matched) lines.push(`--tests-filter=${filter.text}: matches no test of this run`);
	}
	return lines;
}

test "a list names one test a line by module path and name, past blank lines and # comments" {
	const listed = parseListedTests(null, "# slow\n\n/w/a.ms > adds two\r\n  /w/b.ms > a name with > inside  \n");
	assert listed.ok;
	assert listed.value.length == 2;
	assert listed.value[0].path == "/w/a.ms" && listed.value[0].name == "adds two" && listed.value[0].line == 3;
	assert listed.value[1].path == "/w/b.ms" && listed.value[1].name == "a name with > inside";
}

test "a line without a path or a name is refused by its number" {
	for (const bad of ["/w/a.ms", " > name", "/w/a.ms > "]) {
		const listed = parseListedTests(null, `# c\n${bad}\n`);
		assert !listed.ok, bad;
		assert listed.error.startsWith("line 2: "), listed.error;
	}
}

test "only the listed test of the listed module is skipped, and the report counts it and names the rest" {
	const parsed = parseListedTests(null, "/w/a.ms > slow\n/w/a.ms > gone\n");
	assert parsed.ok;
	const listed = parsed.value;
	assert skipsListedTest(listed, "/w/a.ms", "slow");
	assert !skipsListedTest(listed, "/w/a.ms", "fast");
	assert !skipsListedTest(listed, "/w/b.ms", "slow");
	const report = listedTestsReport(listed, "slow.txt");
	assert report.length == 2;
	assert report[0] == "skipped 1 tests listed in slow.txt", report[0];
	assert report[1] == "slow.txt:2: names no test of this run", report[1];
}

test "a filter keeps a test whose path and name, joined as a list line, contain its text" {
	const filters = testFilters(["adds", "b.ms > "]);
	assert keepsFilteredTest(filters, "/w/a.ms", "adds two");
	assert keepsFilteredTest(filters, "/w/b.ms", "anything");
	assert !keepsFilteredTest(filters, "/w/a.ms", "subtracts");
	assert unmatchedTestFilters(filters).length == 0;
}

test "a filter no test matched is named" {
	const filters = testFilters(["adds", "typo"]);
	assert keepsFilteredTest(filters, "/w/a.ms", "adds two");
	const unmatched = unmatchedTestFilters(filters);
	assert unmatched.length == 1;
	assert unmatched[0] == "--tests-filter=typo: matches no test of this run";
}
