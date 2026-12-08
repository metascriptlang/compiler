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

test "E2E C: null stored to a nullable array field is a pointer store" {
	const r = compileToC(`
class Cls { v: int32 = 0; }
struct S { a: int32[] | null; ca: Cls[] | null; sa: string[] | null; }
function clear(h: Ptr<S>): void { h.a = null; h.ca = null; h.sa = null; }
function main(): void { }
`);
	assert r.ok;
	const c = r.value;
	assert !c.contains("memset(&((*h_p0)");
	assert c.contains("(*h_p0).a = MS_NIL");
	assert c.contains("(*h_p0).ca = MS_NIL");
	assert c.contains("(*h_p0).sa = MS_NIL");
}

test "E2E C: null stored to a nullable Map, Set, Promise or unknown field is a pointer store" {
	const r = compileToC(`
struct S { m: Map<string, int32> | null; st: Set<int32> | null; p: Promise<int32> | null; u: unknown | null; }
function clear(h: Ptr<S>): void { h.m = null; h.st = null; h.p = null; h.u = null; }
function main(): void { }
`);
	assert r.ok;
	const c = r.value;
	assert !c.contains("memset(&((*h_p0)");
	assert c.contains("(*h_p0).m = MS_NIL");
	assert c.contains("(*h_p0).st = MS_NIL");
	assert c.contains("(*h_p0).p = MS_NIL");
	assert c.contains("(*h_p0).u = MS_NIL");
}

test "E2E C: null stored to a string or closure nullable field stays a zeroed Maybe value" {
	const r = compileToC(`
struct S { s: string | null; f: ((x: int32) => int32) | null; }
function clear(h: Ptr<S>): void { h.s = null; h.f = null; }
function main(): void { }
`);
	assert r.ok;
	const c = r.value;
	assert c.contains("(*h_p0).s = (Maybe_");
	assert c.contains("(*h_p0).f = (Maybe_");
}
