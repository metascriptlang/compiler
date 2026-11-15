// Keep disk framing beside artifactScalarFields: --tests-in-dir selects modules.
// Use this focused native entry instead of the std-unit module's full test set.
import { publishRows, checkedRowPayload } from "../../checker/stdUnit";
import { readFile, remove } from "std/fs";
import { tmpDir } from "std/os";

test "artifact integrity: published rows carry the exact UTF-8 payload digest" {
	const path = `${tmpDir()}/artifactRows.${performance.now()}.${Math.random()}`;
	const body = "MSSG1\nK\tkey\nQ\tλ\t1\n.";
	assert publishRows(path, body);
	const stored = readFile(path);
	assert remove(path).ok;
	assert stored.ok;
	const expectedSha256 = "a57843353226d7c8067e890c4ed16fa7add3de2a94a179365197255f2f413361";
	assert stored.value == `${body}\nH\t${expectedSha256}`;
}

const RAW_ROWS = "MSSG1\nK\tkey\nQ\tλ\t1\n.";
const ROWS_DIGEST = "a57843353226d7c8067e890c4ed16fa7add3de2a94a179365197255f2f413361";
const SEALED_ROWS = `${RAW_ROWS}\nH\t${ROWS_DIGEST}`;

test "artifact integrity: the exact UTF-8 payload round-trips" {
	assert checkedRowPayload(SEALED_ROWS) == RAW_ROWS;
}

test "artifact integrity: empty payloads retain their exact digest" {
	const digest = "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855";
	assert checkedRowPayload(`\nH\t${digest}`) == "";
}

test "artifact integrity: valid token changes are not trusted" {
	const changed = SEALED_ROWS.replace("\t1\n.", "\t0\n.");
	assert changed != SEALED_ROWS;
	assert checkedRowPayload(changed) == null;
}

test "artifact integrity: unsealed rows are a miss" {
	assert checkedRowPayload(RAW_ROWS) == null;
}

test "artifact integrity: every truncated digest is a miss" {
	for (let cut = 1; cut <= 67; cut += 1) {
		assert checkedRowPayload(SEALED_ROWS.slice(0, SEALED_ROWS.length - cut)) == null;
	}
}

test "artifact integrity: appended bytes are a miss" {
	for (const extra of ["x", "\n", "\0"]) {
		assert checkedRowPayload(SEALED_ROWS + extra) == null;
	}
}

test "artifact integrity: a changed digest is a miss" {
	assert checkedRowPayload(SEALED_ROWS.slice(0, SEALED_ROWS.length - 1) + "0") == null;
}

test "artifact integrity: an unknown digest tag is a miss" {
	assert checkedRowPayload(SEALED_ROWS.replace("\nH\t", "\nJ\t")) == null;
}
