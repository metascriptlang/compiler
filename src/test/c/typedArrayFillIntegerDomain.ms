import { builtModuleC } from "../helpers";

const program = `function main(): void {
	const a = new Uint8Array(8);
	a.fill(7, 1, 5);
	const b = new Int16Array(8);
	b.fill(7, 1, 5);
	console.log(a.join(","), b.join(","));
}
main();`;

const checkedSums = ["msAddI64(", "msSubI64(", "msNegI64(", "msAddAssign("];

function bodyOf(c: string, name: string): string {
	const lines = c.split("\n");
	const start = lines.findIndex((line: string): boolean => line.includes(`${name}__`) && line.endsWith(") {"));
	if (start < 0) return "";
	let end = start + 1;
	while (end < lines.length && lines[end] != "}") end++;
	return lines.slice(start + 1, end).join("\n");
}

function count(text: string, token: string): int32 {
	return text.split(token).length - 1;
}

test "a typed array fill holds its range as integers: no number local, no length getter" {
	for (const mode of ["--release", "--danger"]) {
		const c = builtModuleC("typedArrayFillIntegerDomain", "fill", program, [mode], "core");
		for (const name of ["Uint8Array_fill", "Int16Array_fill"]) {
			const body = bodyOf(c, name);
			assert body != "", `${name} ${mode}\n${c}`;
			assert !body.contains("double") && !body.contains("get_length"), `${name} ${mode}\n${body}`;
		}
	}
}

test "Uint8Array.fill and its helpers carry no conversion check and no checked sum in --release" {
	const c = builtModuleC("typedArrayFillIntegerDomain", "fill", program, ["--release"], "core");
	for (const name of ["relativeWhole", "wrapUint8", "Uint8Array_fill"]) {
		const body = bodyOf(c, name);
		assert body != "", `${name}\n${c}`;
		assert !body.contains("msCheckRange"), `${name}\n${body}`;
		for (const sum of checkedSums) assert count(body, sum) == 0, `${name} ${sum}\n${body}`;
	}
}

test "another element type's fill converts no index under a range check and steps its loop unchecked in --release" {
	const c = builtModuleC("typedArrayFillIntegerDomain", "fill", program, ["--release"], "core");
	const body = bodyOf(c, "Int16Array_fill");
	assert body != "", c;
	assert !body.contains("msCheckRangeI64("), body;
	for (const sum of checkedSums) assert count(body, sum) == 0, `${sum}\n${body}`;
}
