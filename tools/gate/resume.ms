import { sha256 } from "std/crypto/sha256";

export interface ResumeFacts {
	head: string;
	base: string;
	lanes: string[];
	release: boolean;
	lanesAsked: string;
	narrowed: boolean;
	raiser: boolean;
	builder: string;
	known: string;
	hostKnown: string;
	environment: string[];
}

const READ_BY_LANES = ["MSCORPUS_", "GUARD_", "HCR_"];
const SET_BY_THE_GATE = ["MSCORPUS_BUILD_JOBS", "MSCORPUS_JOBS", "GUARD_SHARD", "GUARD_CLAIMS", "HCR_SHARD"];

export function resumeEnvironment(entries: string[]): string[] {
	return entries.filter((entry: string): boolean => {
		if (!READ_BY_LANES.some((head: string): boolean => entry.startsWith(head))) return false;
		const cut = entry.indexOf("=");
		return !SET_BY_THE_GATE.includes(cut < 0 ? entry : entry.substring(0, cut));
	}).sort();
}

function bit(on: boolean): string {
	return on ? "1" : "0";
}

export function digestOf(text: string): string {
	return sha256(text.asBytes()).toHex();
}

export function resumeKey(f: ResumeFacts): string {
	const lines = [
		"gate-resume-v1", `head ${f.head}`, `base ${f.base}`, `lanes ${f.lanes.join(" ")}`,
		`opts ${bit(f.release)}|${f.lanesAsked}|${bit(f.narrowed)}|${bit(f.raiser)}`,
		`builder ${f.builder}`, `known ${f.known}`, `local ${f.hostKnown}`,
	].concat(resumeEnvironment(f.environment));
	return digestOf(lines.join("\n") + "\n");
}

function after(lines: string[], head: string): string[] {
	return lines.filter((line: string): boolean => line.startsWith(head)).map((line: string): string => line.substring(head.length));
}

export function keptFrom(record: string | null, key: string, candidate: string): string[] {
	if (record == null || key == "") return [];
	const lines = record.split("\n");
	if (after(lines, "key ").join("\n") != key || !lines.includes("busy") || after(lines, "cand ").join("\n") != candidate) return [];
	return after(lines, "green ");
}

export function opened(key: string): string {
	return key == "" ? "" : `key ${key}\n`;
}

export function green(lane: string): string {
	return `green ${lane}\n`;
}

export function busy(candidate: string): string {
	return `cand ${candidate}\nbusy\n`;
}

export function logEnded(text: string | null): boolean {
	if (text == null) return false;
	const body = text.endsWith("\n") ? text.substring(0, text.length - 1) : text;
	return body.substring(body.lastIndexOf("\n") + 1) == "END";
}

function facts(): ResumeFacts {
	return { head: "h", base: "b", lanes: ["build", "suite"], release: false, lanesAsked: "", narrowed: true, raiser: false, builder: "1", known: "2", hostKnown: "none", environment: [] };
}

test "the key follows the tree, the lanes, the options, the builder, the known reds and what the lanes read from the environment" {
	const key = resumeKey(facts());
	assert key.length == 64 && key == resumeKey(facts());
	const variants: ResumeFacts[] = [];
	for (let i = 0; i < 9; i++) variants.push(facts());
	variants[0].head = "h2";
	variants[1].base = "b2";
	variants[2].lanes = ["build"];
	variants[3].release = true;
	variants[4].lanesAsked = "build,suite";
	variants[5].raiser = true;
	variants[6].builder = "9";
	variants[7].hostKnown = "3";
	variants[8].environment = ["MSCORPUS_FILTER=leak"];
	for (const other of variants) assert resumeKey(other) != key;
	const width = facts();
	width.environment = ["MSCORPUS_BUILD_JOBS=3", "GUARD_SHARD=0/2", "PATH=/bin", "HCR_SHARD=1/2"];
	assert resumeKey(width) == key;
}

test "what the lanes read is kept in byte order, and what the gate sets itself is left out" {
	assert resumeEnvironment(["MSCORPUS_ONLY=b", "HOME=/h", "GUARD_X=1", "MSCORPUS_JOBS=2", "HCR_Y=2", "GUARD_CLAIMS=/c", "MSCORPUS_FILTER=a"]).join("|") == "GUARD_X=1|HCR_Y=2|MSCORPUS_FILTER=a|MSCORPUS_ONLY=b";
}

test "lanes are kept only from a run on the same key and candidate that ended BUSY" {
	const record = opened("k") + green("build") + green("suite") + busy("c");
	assert keptFrom(record, "k", "c").join(" ") == "build suite";
	assert keptFrom(record, "other", "c").length == 0;
	assert keptFrom(record, "k", "other").length == 0;
	assert keptFrom(record, "", "c").length == 0;
	assert keptFrom(opened("k") + green("build"), "k", "c").length == 0;
	assert keptFrom(null, "k", "c").length == 0;
	assert opened("") == "";
}

test "a log ended when its last line is END" {
	assert logEnded("x\nSECS=1\nRC=0\nEND\n") && logEnded("END");
	assert !logEnded("x\n") && !logEnded("END\nmore\n") && !logEnded(null) && !logEnded("");
}
