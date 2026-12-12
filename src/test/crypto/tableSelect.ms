import { p256Windows, p384Windows } from "std/crypto/pure/pcurveBaseTable";
import { selectAffine } from "std/crypto/pure/kernels/tableSelect";
import { portableForced } from "std/crypto/pure/hw";

// The vector table read against plain indexing: every window and every index (0 selects nothing) of both base
// tables, and a table whose words differ in every lane so a lane or entry mix-up shows. Hosts without a vector tier
// (and MS_CRYPTO_PORTABLE) check that the kernel declines.

function vectorTier(): boolean {
	when (arm64 || amd64 || x86_64) {
		return !portableForced();
	} else {
		return false;
	}
}

function expected(table: Readonly<uint64[]>, first: int32, index: int32, words: int32, w: int32): uint64 {
	return index == 0 ? (0 as uint64) : table[(first + index - 1) * words + w];
}

function mismatches(table: Readonly<uint64[]>, windows: int32, entries: int32, words: int32): int32 {
	let bad = 0;
	let got: uint64[12] = [];
	for (let i = 0; i < windows; i++) {
		for (let index = 0; index <= entries; index++) {
			for (let w = 0; w < 12; w++) got[w] = 0x5555555555555555;
			const base = ((table as Readonly<Span<uint64>>) as Readonly<Ptr<uint64>>) + i * entries * words;
			const took = selectAffine(got as Ptr<uint64>, base, index as uint32, entries, words);
			if (took != vectorTier()) return -1;
			if (!took) continue;
			for (let w = 0; w < words; w++) if (got[w] != expected(table, i * entries, index, words, w)) bad++;
		}
	}
	return bad;
}

function distinct(entries: int32, words: int32): uint64[] {
	const t = new Array<uint64>(entries * words);
	for (let i = 0; i < t.length; i++) t[i] = ((i as uint64) * 0x9e3779b97f4a7c15) ^ 0xa5a5a5a5a5a5a5a5;
	return t;
}

test "P-256 base table: every index of every window reads its entry, 0 reads nothing" {
	assert mismatches(p256Windows, p256Windows.length / (64 * 8), 64, 8) == 0;
}

test "P-384 base table: every index of every window reads its entry, 0 reads nothing" {
	assert mismatches(p384Windows, p384Windows.length / (8 * 12), 8, 12) == 0;
}

test "a table with a distinct word in every lane reads back exactly, both entry widths" {
	assert mismatches(distinct(64, 8), 1, 64, 8) == 0;
	assert mismatches(distinct(8, 12), 1, 8, 12) == 0;
	assert mismatches(distinct(16, 12), 1, 16, 12) == 0;
}

test "an index past the last entry reads nothing" {
	let got: uint64[12] = [];
	for (let w = 0; w < 12; w++) got[w] = 1;
	const t = distinct(64, 8);
	if (selectAffine(got as Ptr<uint64>, (t as Readonly<Span<uint64>>) as Readonly<Ptr<uint64>>, 65, 64, 8)) {
		for (let w = 0; w < 8; w++) assert got[w] == 0;
	}
}
