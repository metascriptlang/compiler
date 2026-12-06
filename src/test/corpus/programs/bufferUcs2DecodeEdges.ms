// @stdout: odd3 1 [61]
// @stdout: loneHighEnd 2 [61 d83d]
// @stdout: highThenAscii 2 [d83d 61]
// @stdout: pair 2 [d83d de00]
// @stdout: view 2 d83d de00
// @stdout: roundTrip 1800 true
// note: ucs2Text reads its input with no bounds check, so each shape that could push a unit read past the data runs here under every backend, and the AddressSanitizer cell reports an over-read.

function show(name: string, bytes: int32[], from: int32, to: int32): void {
	const buf = Buffer.alloc(bytes.length);
	for (let i: int32 = 0; i < bytes.length; i++) buf[i] = bytes[i] as uint8;
	const s = buf.toStringEncoded("utf16le", from, to);
	let units = "";
	for (let i: int32 = 0; i < s.length; i++) units = units + (i > 0 ? " " : "") + s.charCodeAt(i).toString(16);
	console.log(`${name} ${s.length} [${units}]`);
}

function main(): void {
	show("empty", [], 0, 0);
	show("one", [0x61], 0, 1);
	show("odd3", [0x61, 0x00, 0x62], 0, 3);
	show("odd5", [0x3D, 0xD8, 0x00, 0xDE, 0x41], 0, 5);
	show("loneHighEnd", [0x61, 0x00, 0x3D, 0xD8], 0, 4);
	show("loneHighEndOdd", [0x61, 0x00, 0x3D, 0xD8, 0x00], 0, 5);
	show("loneLowEnd", [0x00, 0xDE], 0, 2);
	show("highThenAscii", [0x3D, 0xD8, 0x61, 0x00], 0, 4);
	show("highHigh", [0x3D, 0xD8, 0x3D, 0xD8], 0, 4);
	show("highHighLow", [0x3D, 0xD8, 0x3D, 0xD8, 0x00, 0xDE], 0, 6);
	show("lowHigh", [0x00, 0xDE, 0x3D, 0xD8], 0, 4);
	show("pair", [0x3D, 0xD8, 0x00, 0xDE], 0, 4);
	show("bmp", [0xAC, 0x20, 0x00, 0x08, 0x7F, 0x00, 0x80, 0x00], 0, 8);
	show("rangeOdd", [0x61, 0x00, 0x62, 0x00, 0x63, 0x00], 1, 5);
	show("rangeCutsPair", [0x3D, 0xD8, 0x00, 0xDE, 0x61, 0x00], 0, 2);
	show("rangeStartsInPair", [0x3D, 0xD8, 0x00, 0xDE, 0x61, 0x00], 2, 6);
	show("rangePastEnd", [0x3D, 0xD8, 0x00, 0xDE], 0, 99);
	const whole = Buffer.from([0x00, 0x3D, 0xD8, 0x00, 0xDE, 0x00]);
	const view = whole.subarray(1, 5);
	const s = view.toStringEncoded("ucs2", 0, view.length);
	console.log(`view ${s.length} ${s.charCodeAt(0).toString(16)} ${s.charCodeAt(1).toString(16)}`);
	const odd = whole.subarray(1, 4).toStringEncoded("utf16le", 0, 3);
	console.log(`oddView ${odd.length} ${odd.charCodeAt(0).toString(16)}`);
	const text = "aé€\u{1F600}b".repeat(300);
	const round = Buffer.fromString(text, "utf16le").toStringEncoded("utf16le", 0, text.length * 2);
	console.log(`roundTrip ${round.length} ${round == text}`);
}

main();
