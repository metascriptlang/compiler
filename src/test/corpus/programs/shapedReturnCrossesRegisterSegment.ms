// @stdout: 900 n0
// @skip-js: 900 frames of 80 locals overflow node's default stack (RangeError: Maximum call stack size exceeded)
// note: a struct returned through a recursion whose frames together pass the Raiser's 65536-slot register segment comes back whole.

struct Named { name: string; n: int64 }

function make(i: int64): Named {
	const t: Named = { name: "n" + i.toString(), n: i };
	return t;
}

function wide(d: int64): Named {
	if (d == 0) return make(0);
	const r = wide(d - 1);
	const a0: int64 = d + 0;
	const a1: int64 = d + 1;
	const a2: int64 = d + 2;
	const a3: int64 = d + 3;
	const a4: int64 = d + 4;
	const a5: int64 = d + 5;
	const a6: int64 = d + 6;
	const a7: int64 = d + 7;
	const a8: int64 = d + 8;
	const a9: int64 = d + 9;
	const a10: int64 = d + 10;
	const a11: int64 = d + 11;
	const a12: int64 = d + 12;
	const a13: int64 = d + 13;
	const a14: int64 = d + 14;
	const a15: int64 = d + 15;
	const a16: int64 = d + 16;
	const a17: int64 = d + 17;
	const a18: int64 = d + 18;
	const a19: int64 = d + 19;
	const a20: int64 = d + 20;
	const a21: int64 = d + 21;
	const a22: int64 = d + 22;
	const a23: int64 = d + 23;
	const a24: int64 = d + 24;
	const a25: int64 = d + 25;
	const a26: int64 = d + 26;
	const a27: int64 = d + 27;
	const a28: int64 = d + 28;
	const a29: int64 = d + 29;
	const a30: int64 = d + 30;
	const a31: int64 = d + 31;
	const a32: int64 = d + 32;
	const a33: int64 = d + 33;
	const a34: int64 = d + 34;
	const a35: int64 = d + 35;
	const a36: int64 = d + 36;
	const a37: int64 = d + 37;
	const a38: int64 = d + 38;
	const a39: int64 = d + 39;
	const a40: int64 = d + 40;
	const a41: int64 = d + 41;
	const a42: int64 = d + 42;
	const a43: int64 = d + 43;
	const a44: int64 = d + 44;
	const a45: int64 = d + 45;
	const a46: int64 = d + 46;
	const a47: int64 = d + 47;
	const a48: int64 = d + 48;
	const a49: int64 = d + 49;
	const a50: int64 = d + 50;
	const a51: int64 = d + 51;
	const a52: int64 = d + 52;
	const a53: int64 = d + 53;
	const a54: int64 = d + 54;
	const a55: int64 = d + 55;
	const a56: int64 = d + 56;
	const a57: int64 = d + 57;
	const a58: int64 = d + 58;
	const a59: int64 = d + 59;
	const a60: int64 = d + 60;
	const a61: int64 = d + 61;
	const a62: int64 = d + 62;
	const a63: int64 = d + 63;
	const a64: int64 = d + 64;
	const a65: int64 = d + 65;
	const a66: int64 = d + 66;
	const a67: int64 = d + 67;
	const a68: int64 = d + 68;
	const a69: int64 = d + 69;
	const a70: int64 = d + 70;
	const a71: int64 = d + 71;
	const a72: int64 = d + 72;
	const a73: int64 = d + 73;
	const a74: int64 = d + 74;
	const a75: int64 = d + 75;
	const a76: int64 = d + 76;
	const a77: int64 = d + 77;
	const a78: int64 = d + 78;
	const a79: int64 = d + 79;
	const sum = a0+a1+a2+a3+a4+a5+a6+a7+a8+a9+a10+a11+a12+a13+a14+a15+a16+a17+a18+a19+a20+a21+a22+a23+a24+a25+a26+a27+a28+a29+a30+a31+a32+a33+a34+a35+a36+a37+a38+a39+a40+a41+a42+a43+a44+a45+a46+a47+a48+a49+a50+a51+a52+a53+a54+a55+a56+a57+a58+a59+a60+a61+a62+a63+a64+a65+a66+a67+a68+a69+a70+a71+a72+a73+a74+a75+a76+a77+a78+a79;
	return { name: r.name, n: r.n + 1 + (sum - (80 * d + 3160)) };
}

const w = wide(900);
console.log(w.n.toString() + " " + w.name);
