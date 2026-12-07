import { compileToC } from "../helpers";

const SOURCE = `
type Visit = CFunction<(p: Ptr<void>) => void>;
type Quiet = NoThrow<CFunction<(p: Ptr<void>) => void>>;
struct A { f: Visit; k: int32; }
struct B { f: Quiet; k: int32; }
function calm(p: Ptr<void>): void { }
function useA(v: Visit): void { }
function useB(v: Quiet): void { useA(v); }
const a: A = { f: calm, k: 1 };
const b: B = { f: calm, k: 2 };
useB(calm);
useA(b.f);
console.log(a.k + b.k);
`;

function fnPtrFields(code: string): string[] {
	const fields: string[] = [];
	for (const line of code.split("\n")) {
		const text = line.trim();
		if (text.startsWith("msFnPtr_") && text.endsWith(" f;")) fields.push(text);
	}
	return fields;
}

test "C: a NoThrow<CFunction<F>> field is the same C function-pointer type as a CFunction<F> field" {
	const result = compileToC(SOURCE);
	assert result.ok, result.error;
	const fields = fnPtrFields(result.value);
	assert fields.length == 2, fields.join(" | ");
	assert fields[0] == fields[1], fields.join(" | ");
}
