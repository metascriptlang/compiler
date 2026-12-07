// The slot sites a function value reaches besides a plain argument: each refuses a function that can raise
// and takes one that cannot, because NoThrow<F> and F convert both ways at the type level.
import { hasError, strictErrorCount } from "./helpers";

const SETUP = `
type Visit = NoThrow<CFunction<(p: Ptr<void>) => void>>;
type Plain = CFunction<(p: Ptr<void>) => void>;
interface Holder { visit: Visit; }
struct Inner { f: Visit; }
struct Outer { inner: Inner; k: int32; }
struct Box<T> { v: T; }
struct Slot<T> { f: NoThrow<CFunction<(x: T) => void>>; }
function calm(p: Ptr<void>): void { }
function risky(p: Ptr<void>): void { throw new Error("x"); }
function calmInt(x: int32): void { }
function riskyInt(x: int32): void { throw new Error("x"); }
function calmStr(x: string): void { }
function riskyStr(x: string): void { throw new Error("x"); }
`;

interface Site { name: string; body: string; quiet: string; loud: string; }

const SITES: Site[] = [
	{ name: "a return", body: "function r(): Visit { return $; }", quiet: "calm", loud: "risky" },
	{ name: "a generic call argument", body: "function g<T>(v: NoThrow<CFunction<(p: T) => void>>): void { }\ng($);", quiet: "calm", loud: "risky" },
	{ name: "a generic call argument beside a type argument", body: "function g<T>(v: NoThrow<CFunction<(p: Ptr<void>) => void>>, t: T): void { }\ng($, 1);", quiet: "calm", loud: "risky" },
	{ name: "an array literal element", body: "const a: Visit[] = [$];", quiet: "calm", loud: "risky" },
	{ name: "a push", body: "const a: Visit[] = [];\na.push($);", quiet: "calm", loud: "risky" },
	{ name: "a default parameter", body: "function d(v: Visit = $): void { }", quiet: "calm", loud: "risky" },
	{ name: "a field of a nested literal", body: "const o: Outer = { inner: { f: $ }, k: 1 };", quiet: "calm", loud: "risky" },
	{ name: "the first arm of a conditional", body: "const c = true;\nconst v: Visit = c ? $ : calm;", quiet: "calm", loud: "risky" },
	{ name: "the second arm of a conditional", body: "const c = true;\nconst v: Visit = c ? calm : $;", quiet: "calm", loud: "risky" },
	{ name: "the right side of ??", body: "function pick(n: Visit | null): Visit { return n ?? $; }", quiet: "calm", loud: "risky" },
	{ name: "a class field initializer", body: "class K { f: Visit = $; }", quiet: "calm", loud: "risky" },
	{ name: "an assignment to a variable", body: "let v: Visit = calm;\nv = $;", quiet: "calm", loud: "risky" },
	{ name: "an assignment to a field", body: "const h: Holder = { visit: calm };\nh.visit = $;", quiet: "calm", loud: "risky" },
	{ name: "a generic struct field, instantiated", body: "const s: Slot<int32> = { f: $ };", quiet: "calmInt", loud: "riskyInt" },
];

function failures(wantRefused: boolean): string[] {
	const bad: string[] = [];
	for (const site of SITES) {
		const refused = hasError(SETUP + site.body.replace("$", site.loud), "does not convert to NoThrow<");
		const quietErrors = strictErrorCount(SETUP + site.body.replace("$", site.quiet));
		if (wantRefused && !refused) bad.push(site.name);
		if (!wantRefused && quietErrors != 0) bad.push(site.name + " (" + String(quietErrors) + " errors)");
	}
	return bad;
}

test "noThrowSites: a function that can raise is refused at every slot site" {
	const bad = failures(true);
	assert bad.length == 0, bad.join("; ");
}

test "noThrowSites: a function that raises nothing is accepted at every slot site" {
	const bad = failures(false);
	assert bad.length == 0, bad.join("; ");
}

test "noThrowSites: Box<NoThrow<F>> and Box<F> are distinct instances, refused in both directions" {
	assert hasError(SETUP + "function f(b: Box<Plain>): Box<Visit> { return b; }", "not assignable to type 'Box<NoThrow<function>>'");
	assert hasError(SETUP + "function f(b: Box<Visit>): Box<Plain> { return b; }", "not assignable to type 'Box<function>'");
	assert strictErrorCount(SETUP + "function f(b: Box<Visit>): Box<Visit> { return b; }") == 0;
}

test "noThrowSites: an array of NoThrow<F> and an array of F are distinct, refused in both directions" {
	assert hasError(SETUP + "function f(b: Plain[]): Visit[] { return b; }", "memory layout differs");
	assert hasError(SETUP + "function f(b: Visit[]): Plain[] { return b; }", "memory layout differs");
}

test "noThrowSites: a generic struct field takes NoThrow through each instance" {
	const twice = SETUP + "const a: Slot<int32> = { f: calmInt };\nconst b: Slot<string> = { f: calmStr };";
	assert strictErrorCount(twice) == 0;
	assert hasError(SETUP + "const b: Slot<string> = { f: riskyStr };", "does not convert to NoThrow<(x: string) => void>");
	assert hasError(SETUP + "const a: Slot<int32> = { f: riskyInt };", "does not convert to NoThrow<(x: int32) => void>");
}

test "noThrowSites: a generic alias parameter is refused like CFunction<F> and Sendable<F>" {
	assert hasError("type Wrap<F> = NoThrow<F>;", "NoThrow<F> takes a function type, got 'F'");
}
