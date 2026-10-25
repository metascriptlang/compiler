// @stdout: round:a:1
// @stdout: nested:x:2:true
// @stdout: field:k:3:z
// @stdout: length:value: expected 2 elements, got 1; field '[0]': expected string, got null; field '[1]': expected int, got null
// @stdout: kind:field '[0]': expected string, got int; field '[1]': expected int, got string
// @stdout: root:expected array at top level, got object
// @stdout: nested-length:field '[1]': expected 2 elements, got 3; field '[1][0]': expected int, got null; field '[1][1]': expected boolean, got null
// note: a tuple decodes from a JSON array element by element through the strict macro, a nested tuple and a tuple struct
// field included; a wrong length, a wrong element kind and a non-array root are errors naming their path. The root check
// is written here as the JSON facade writes it.
import { JsonKind } from "std/serialize/json/types";
import { jsonValueToStructE, jsonRootIsArray, parseJson } from "std/serialize/json";
import { reqTuple, reqString, reqBoolean, reqInt64, at, kindName, joinDecodeErrors } from "std/serialize/json/accessors";

interface Holder { id: string; pair: [int32, string]; }

function decode<T>(input: string): Result<T, string> {
	const pr = parseJson(input);
	if (!pr.ok) return Result.err(pr.error);
	const root = pr.value;
	const rootKind = jsonRootIsArray(null as T | null) ? JsonKind.Array : JsonKind.Object;
	if (root == null || root.kind != rootKind) return Result.err("expected " + kindName(rootKind) + " at top level, got " + (root == null ? "null" : kindName(root.kind)));
	const errs: string[] = [];
	const v: T = jsonValueToStructE(root, null as T | null, errs, "");
	if (errs.length > 0) return Result.err(joinDecodeErrors(errs));
	return Result.ok(v);
}

const source: [string, int32] = ["a", 1];
const round = decode<[string, int32]>(JSON.stringify(source));
if (round.ok) console.log("round:" + round.value[0] + ":" + round.value[1].toString());

const nested = decode<[string, [int32, boolean]]>("[\"x\",[2,true]]");
if (nested.ok) console.log("nested:" + nested.value[0] + ":" + nested.value[1][0].toString() + ":" + nested.value[1][1].toString());

const holder = decode<Holder>("{\"id\":\"k\",\"pair\":[3,\"z\"]}");
if (holder.ok) console.log("field:" + holder.value.id + ":" + holder.value.pair[0].toString() + ":" + holder.value.pair[1]);

const short = decode<[string, int32]>("[\"a\"]");
if (!short.ok) console.log("length:" + short.error);
const wrongKind = decode<[string, int32]>("[1,\"a\"]");
if (!wrongKind.ok) console.log("kind:" + wrongKind.error);
const notArray = decode<[string, int32]>("{}");
if (!notArray.ok) console.log("root:" + notArray.error);
const deep = decode<[string, [int32, boolean]]>("[\"x\",[2,true,false]]");
if (!deep.ok) console.log("nested-length:" + deep.error);
