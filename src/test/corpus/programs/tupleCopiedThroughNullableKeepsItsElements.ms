// @stdout: alias b none | plain c none | field x1 none | param x2 none | local x3 | named y4
// @stdout: fallback ready default | typed ready default | scalar x5 d0 | top d0
// note: a tuple read through an optional field, a nullable parameter or local, or a `??` fallback keeps its elements, whether they are closures, a string or a scalar. Before, the Raiser read a tuple element of an aliased type (`Accessor<string>`) by field name ("expected an object, got value kind Array" in its copy hook), leaked the array a nullable tuple's copy addressed ("1 array items live after program end"), and an untyped array literal after `??` was no tuple on any backend (C stopped at an unresolved type, JS and the Raiser destructured an object).
type Accessor<T> = () => T;
type Setter<T> = (v: T) => void;
type Name<T> = T;

interface AliasOptions { selectionState?: [Accessor<string>, Setter<string>]; }
interface PlainOptions { selectionState?: [() => string, (v: string) => void]; }
interface Labelled { t?: [string, int32]; }

let held = "a";

function aliasCopy(o: AliasOptions): string {
	const s = o.selectionState;
	if (s == null) return "none";
	const copy = s;
	copy[1]("b");
	return copy[0]();
}

function plainCopy(o: PlainOptions): string {
	const s = o.selectionState;
	if (s == null) return "none";
	const copy = s;
	copy[1]("c");
	return copy[0]();
}

function fieldCopy(o: Labelled): string {
	const s = o.t;
	if (s == null) return "none";
	const c = s;
	return `${c[0]}${c[1]}`;
}

function paramCopy(t: [string, int32] | null): string {
	if (t == null) return "none";
	const c = t;
	return `${c[0]}${c[1]}`;
}

function localCopy(): string {
	const t: [string, int32] | null = ["x", 3];
	if (t == null) return "none";
	const c = t;
	return `${c[0]}${c[1]}`;
}

function namedCopy(t: [Name<string>, int32]): string {
	const c = t;
	return `${c[0]}${c[1]}`;
}

function fallback(o: PlainOptions): string {
	const [read, write] = o.selectionState ?? [(): string => "default", (v: string): void => {}];
	write("ready");
	return read();
}

function emptySelection(): [() => string, (v: string) => void] {
	return [(): string => "default", (v: string): void => {}];
}

function typedFallback(o: PlainOptions): string {
	const [read, write] = o.selectionState ?? emptySelection();
	write("ready");
	return read();
}

function scalarFallback(o: Labelled): string {
	const [a, b] = o.t ?? ["d", 0];
	return `${a}${b}`;
}

const reader: Accessor<string> = (): string => held;
const writer: Setter<string> = (x: string): void => { held = x; };
const alias = `alias ${aliasCopy({ selectionState: [reader, writer] })} ${aliasCopy({})}`;
const plain = `plain ${plainCopy({ selectionState: [(): string => held, (x: string): void => { held = x; }] })} ${plainCopy({})}`;
console.log(`${alias} | ${plain} | field ${fieldCopy({ t: ["x", 1] })} ${fieldCopy({})} | param ${paramCopy(["x", 2])} ${paramCopy(null)} | local ${localCopy()} | named ${namedCopy(["y", 4])}`);

let state = "";
const read = (): string => state;
const write = (next: string): void => { state = next; };
const first = `fallback ${fallback({ selectionState: [read, write] })} ${fallback({})}`;
state = "";
const second = `typed ${typedFallback({ selectionState: [read, write] })} ${typedFallback({})}`;
const top: Labelled = {};
const [ta, tb] = top.t ?? ["d", 0];
console.log(`${first} | ${second} | scalar ${scalarFallback({ t: ["x", 5] })} ${scalarFallback({})} | top ${ta}${tb}`);
