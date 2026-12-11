// @stdout: gen 0,2,4,
// @stdout: continue 1,3,5,
// @stdout: empty []
// @stdout: nested 10,10,30,30,|end,|10,|end,
// @stdout: raising 1,f,caught,f,f,4,f,
// @stdout: grows 1,2,4
// @stdout: destructured 3,11,
// @stdout: chars ac
// @stdout: set 4,6,
// @stdout: scheme 4 0

function* evens(n: int32): Iterator<int32> {
	for (const x of [0, 1, 2, 3, 4, 5]) {
		if (x >= n) break;
		if (x % 2 == 1) continue;
		yield x;
	}
}

function continueSkips(xs: int32[]): string {
	let out = "";
	for (const x of xs) {
		if (x % 2 == 0) continue;
		out += `${x},`;
	}
	return out;
}

function nested(): string {
	let out = "";
	for (const a of [1, 2, 3]) {
		for (const b of [10, 20, 30]) {
			if (b == 20) continue;
			switch (a) {
				case 2: continue;
				case 3: break;
				default: out += `${a * b},`;
			}
			if (a == 3 && b == 30) break;
			out += `${b},`;
		}
		out += "|";
		if (a == 2) continue;
		out += "end,";
	}
	return out;
}

function raising(xs: int32[]): string {
	let out = "";
	for (const x of xs) {
		try {
			if (x == 2) throw new Error("two");
			if (x == 3) continue;
			out += `${x},`;
		} catch (e) {
			out += "caught,";
			continue;
		} finally {
			out += "f,";
		}
	}
	return out;
}

function growsThenBreaks(): string {
	const xs: int32[] = [1, 2, 3];
	let out = "";
	for (const x of xs) {
		out += `${x},`;
		if (x == 2) {
			xs.push(9);
			break;
		}
	}
	return out + xs.length;
}

function destructured(): string {
	let out = "";
	for (const [k, v] of [[1, 2], [3, 4], [5, 6]]) {
		if (k == 3) continue;
		out += `${k + v},`;
	}
	return out;
}

function chars(s: string): string {
	let out = "";
	for (const c of s) {
		if (c == "b".code) continue;
		out += c;
	}
	return out;
}

function setItems(): string {
	let out = "";
	for (const x of new Set<int32>([4, 5, 6])) {
		if (x == 5) continue;
		out += `${x},`;
	}
	return out;
}

function schemeAt(schemes: string[], text: string, at: int32): int32 {
	for (const s of schemes) {
		if (text.slice(at).startsWith(s)) return s.length as int32;
	}
	return 0;
}

let g = "";
for (const x of evens(5)) g += `${x},`;
console.log("gen " + g);
console.log("continue " + continueSkips([1, 2, 3, 4, 5]));
console.log("empty [" + continueSkips([]) + "]");
console.log("nested " + nested());
console.log("raising " + raising([1, 2, 3, 4]));
console.log("grows " + growsThenBreaks());
console.log("destructured " + destructured());
console.log("chars " + chars("abcb"));
console.log("set " + setItems());
console.log("scheme " + schemeAt(["ftp", "http", "https"], "xhttps://", 1) + " " + schemeAt([], "x", 0));
