import { builtModuleC } from "../helpers";
import { cwd } from "std/process";
import { readFile, readDir } from "std/fs";

const program = `function main(): void {
	const b = Buffer.fromArray([1, 2, 3, 2]);
	const at: number = 1;
	console.log(b.indexOf(2, at), b.lastIndexOf(2, at + 2), b.includes(3, at));
}
main();`;

const checkedSums = ["msAddI64(", "msSubI64(", "msAddAssign(", "msSubAssign("];

function bufferModuleC(flags: string[]): string {
	const own = builtModuleC("bufferSearchChecks", "search", program, flags);
	if (own.startsWith("error:")) return own;
	const at = `${cwd()}/out/bufferSearchChecks/search/out`;
	for (const mode of readDir(at)) {
		const text = readFile(`${at}/${mode}/SstdZcoreZbufferZindexOcms.c`);
		if (text.ok) return text.value;
	}
	return "error: no C unit for std/core/buffer";
}

function bodyOf(c: string, name: string): string {
	const lines = c.split("\n");
	const start = lines.findIndex((line: string): boolean => line.includes(` ${name}__`) && line.endsWith(") {"));
	if (start < 0) return "";
	let end = start + 1;
	while (end < lines.length && lines[end] != "}") end++;
	return lines.slice(start + 1, end).join("\n");
}

function count(text: string, token: string): int32 {
	return text.split(token).length - 1;
}

test "a Buffer byte search converts its value and offset with no range check and sums nothing checked in --release" {
	const c = bufferModuleC(["--release"]);
	for (const name of ["byteSearchIndex", "lastIndexOf"]) {
		const body = bodyOf(c, name);
		assert body != "", `${name}\n${c}`;
		assert !body.contains("msCheckRange"), `${name}\n${body}`;
		for (const sum of checkedSums) assert count(body, sum) == 0, `${name} ${sum}\n${body}`;
	}
}

test "a Buffer byte search reaches its wide-value path only as the call it returns" {
	const c = bufferModuleC(["--release"]);
	for (const [name, wide] of [["byteSearchIndex", "byteSearchWide__"], ["lastIndexOf", "lastIndexOfWide__"]]) {
		const body = bodyOf(c, name);
		assert body != "", `${name}\n${c}`;
		const calls = body.split("\n").filter((line: string): boolean => line.includes(wide));
		assert calls.length == 1 && calls[0].trim().startsWith("return "), `${name}\n${body}`;
	}
}
