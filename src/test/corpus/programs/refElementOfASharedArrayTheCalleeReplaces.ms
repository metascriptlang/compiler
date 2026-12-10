// @stdout: shared 7 8 | shadow 9 2 2 | other 9 2 | length 9 2 | text x y 1 | local 5 | out 8
let S: int32[] = [1, 2];
function replaceShared(ref e: int32): void { S = [7, 8]; e = 9; }

let V: Vec<int32> = [1, 2];
function replaceShadow(ref e: int32): void {
	let V: Vec<int32> = [3];
	V = [7, 8];
	e = 9;
}

let Strs: Vec<string> = ["a", "b"];
function growOther(ref e: int32): void { Strs.length = 5; e = 9; }

let X: Vec<int32> = [1, 2];
function readLength(ref e: int32): void { e = X.length as int32 + 7; }

let T: string[] = ["a", "b"];
function replaceText(ref e: string): void { T = ["x", "y"]; e = e + "!"; }

function replaceByValueParam(ref e: int32, xs: Vec<int32>): void { xs = [7, 8]; e = xs[0] - 4; }

let Q: Vec<int32> = [1, 2];
function setOut(out e: int32): void { e = 8; }

function main(): void {
	const out: string[] = [];
	replaceShared(S[0]);
	out.push(`shared ${S[0]} ${S[1]}`);
	replaceShadow(V[0]);
	out.push(`shadow ${V[0]} ${V[1]} ${V.length}`);
	let mine: Vec<int32> = [1, 2];
	growOther(mine[0]);
	out.push(`other ${mine[0]} ${mine[1]}`);
	readLength(X[0]);
	out.push(`length ${X[0]} ${X.length}`);
	replaceText(T[0]);
	out.push(`text ${T[0]} ${T[1]} ${T.length - 1}`);
	let own: Vec<int32> = [0];
	replaceByValueParam(own[0], [5]);
	out.push(`local ${own[0] + 2}`);
	setOut(Q[0]);
	out.push(`out ${Q[0]}`);
	console.log(out.join(" | "));
}
main();
