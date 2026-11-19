import { JsonKind, JsonValue } from "std/serialize/json/types";
import { stringify } from "std/serialize/json/stringify";
import { jsonString } from "std/serialize/json/builder";

function member(of: JsonValue, key: string): JsonValue | null {
	if (of.kind != JsonKind.Object) return null;
	const at = of.keys.lastIndexOf(key);
	return at < 0 ? null : of.values[at];
}

function unanswered(approved: JsonValue | null): boolean {
	if (approved == null || approved.kind == JsonKind.Null) return true;
	if (approved.kind == JsonKind.Bool) return !approved.boolVal;
	return approved.kind == JsonKind.String && approved.strVal == "";
}

export function unapprovedRows(before: JsonValue, now: JsonValue): Result<string[], string> {
	const rows: string[] = [];
	if (now.kind != JsonKind.Object) return Result.err("the known reds are not an object of lanes");
	for (let i = 0; i < now.keys.length; i++) {
		const lane = now.keys[i];
		const held = now.values[i];
		if (held.kind != JsonKind.Object) return Result.err(`lane ${lane} is not an object of rows`);
		const was = member(before, lane);
		for (let j = 0; j < held.keys.length; j++) {
			if (was != null && member(was, held.keys[j]) != null) continue;
			const row = held.values[j];
			if (row.kind != JsonKind.Object && row.kind != JsonKind.Null) return Result.err(`${lane} · ${held.keys[j]} is not a row`);
			if (unanswered(member(row, "approved"))) rows.push(`  needs approval: ${lane} · ${held.keys[j]}`);
		}
	}
	return Result.ok(rows);
}

export function unnotedRows(known: JsonValue, file: string): string[] {
	const rows: string[] = [];
	if (known.kind != JsonKind.Object) return rows;
	for (let i = 0; i < known.keys.length; i++) {
		const held = known.values[i];
		if (held.kind != JsonKind.Object) continue;
		for (let j = 0; j < held.keys.length; j++) {
			if (unanswered(member(held.values[j], "note"))) rows.push(`  no reason: ${known.keys[i]} · ${held.keys[j]} (${file})`);
		}
	}
	return rows;
}

function quoted(text: string): string {
	return stringify(jsonString(text));
}

export function formatKnown(known: JsonValue, dropped: string[]): Result<string, string> {
	if (known.kind != JsonKind.Object) return Result.err("the known reds are not an object of lanes");
	const lanes: string[] = [];
	for (const lane of known.keys.slice().sort()) {
		const held = member(known, lane);
		if (held == null || held.kind != JsonKind.Object) return Result.err(`lane ${lane} is not an object of rows`);
		const rows: string[] = [];
		for (const name of held.keys.slice().sort()) {
			if (dropped.includes(`${lane}\t${name}`)) continue;
			const row = member(held, name);
			rows.push(`    ${quoted(name)}: ${row == null ? "null" : stringify(row)}`);
		}
		lanes.push(`  ${quoted(lane)}: {${rows.length == 0 ? "" : `\n${rows.join(",\n")}\n  `}}`);
	}
	return Result.ok(`{\n${lanes.join(",\n")}\n}\n`);
}

export function heldRows(known: JsonValue, rows: string[]): string[] {
	return rows.filter((row: string): boolean => {
		const cut = row.indexOf("\t");
		if (cut < 0) return false;
		const held = member(known, row.substring(0, cut));
		return held != null && member(held, row.substring(cut + 1)) != null;
	});
}

function parsed(text: string): JsonValue {
	const made = JSON.parseValue(text);
	if (!made.ok) throw new Error("the test's own JSON does not parse");
	return made.value;
}

test "a row the merge base lacks needs approval until its approved field holds words" {
	const before = parsed(`{"corpus":{"old [c]":{"since":"a","note":"n"}}}`);
	const now = parsed(`{"corpus":{"old [c]":{"since":"a","note":"n"},"new [c]":{"since":"b","note":"n"},"said [c]":{"since":"b","note":"n","approved":"2026-11-19 ok"},"empty [c]":{"since":"b","note":"n","approved":""}},"guard":{"g":{"since":"b","note":""}}}`);
	const rows = unapprovedRows(before, now);
	assert rows.ok && rows.value.join("|") == "  needs approval: corpus · new [c]|  needs approval: corpus · empty [c]|  needs approval: guard · g";
}

test "a lane that is no object of rows is refused by name" {
	const rows = unapprovedRows(parsed("{}"), parsed(`{"corpus":[]}`));
	assert !rows.ok && rows.error == "lane corpus is not an object of rows";
}

test "the written form sorts lanes and rows and keeps each row on one line" {
	const text = formatKnown(parsed(`{"guard":{},"corpus":{"b [c]":{"since":"x","note":"q \\"r\\""},"a [c]":{"since":"y","note":""}}}`), []);
	assert text.ok && text.value == `{\n  "corpus": {\n    "a [c]": {"since":"y","note":""},\n    "b [c]": {"since":"x","note":"q \\"r\\""}\n  },\n  "guard": {}\n}\n`;
}

test "a dropped row leaves its lane, and only rows the file holds count as held" {
	const known = parsed(`{"corpus":{"a [c]":{"since":"y","note":""}},"guard":{"g":{"since":"x","note":""}}}`);
	const text = formatKnown(known, ["corpus\ta [c]"]);
	assert text.ok && text.value == `{\n  "corpus": {},\n  "guard": {\n    "g": {"since":"x","note":""}\n  }\n}\n`;
	assert heldRows(known, ["corpus\ta [c]", "corpus\tnone", "tests\tg", "no tab"]).join("|") == "corpus\ta [c]";
}

test "a row whose note is empty or missing is named with its file" {
	const rows = unnotedRows(parsed(`{"corpus":{"a [c]":{"since":"y","note":""},"b [c]":{"since":"y","note":"card x"},"c [c]":{"since":"y"}}}`), "known.json");
	assert rows.join("|") == "  no reason: corpus · a [c] (known.json)|  no reason: corpus · c [c] (known.json)";
}
