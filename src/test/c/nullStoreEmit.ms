// A null stored through a pointer-shaped slot is a plain pointer store, not a memset of the slot.

import { compileToC } from "../helpers";

test "E2E C: null stored to an extern-struct Ptr<T> | null field is a pointer store" {
	const r = compileToC(`
extern struct Node from "msNode" { next: Ptr<Node> | null; }
function clear(n: Ptr<Node>): void { n.next = null; }
function main(): void { }
`);
	assert r.ok;
	const c = r.value;
	assert !c.contains("memset(&((*n_p0).next)");
	assert c.contains("(*n_p0).next = MS_NIL");
}

test "E2E C: null stored to a plain-struct Ptr<T> | null field is a pointer store" {
	const r = compileToC(`
struct Plain { next: Ptr<Plain> | null; v: int32; }
function clear(n: Ptr<Plain>): void { n.next = null; }
function main(): void { }
`);
	assert r.ok;
	const c = r.value;
	assert !c.contains("memset(&((*n_p0).next)");
	assert c.contains("(*n_p0).next = MS_NIL");
}

test "E2E C: null stored through a Ptr<Ptr<T>> element is a pointer store" {
	const r = compileToC(`
struct Plain { v: int32; }
function clear(pp: Ptr<Ptr<Plain> | null>): void { pp[0] = null; }
function main(): void { }
`);
	assert r.ok;
	const c = r.value;
	assert !c.contains("memset(&(pp_p0[0])");
	assert c.contains("pp_p0[0] = MS_NIL");
}

test "E2E C: null stored to a nullable class-ref field is a pointer store" {
	const r = compileToC(`
class Cls { other: Cls | null = null; }
function clear(k: Cls): void { k.other = null; }
function main(): void { }
`);
	assert r.ok;
	const c = r.value;
	assert !c.contains("memset(&((*k_p0).other)");
	assert c.contains("(*k_p0).other = MS_NIL");
}
