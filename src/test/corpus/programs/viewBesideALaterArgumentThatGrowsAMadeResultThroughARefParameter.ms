// @stdout: true | 4 6 | 1,2,3
class Log { root: uint8[] = [5]; }
class Client { sender: uint8[] = [1, 2, 3]; log: Log = new Log(); }

function bytesOf(text: string): uint8[] {
	let bytes: uint8[] = [];
	for (const byte of text.asBytes()) bytes.push(byte);
	return bytes;
}

function appendField(ref bytes: uint8[], text: string): void {
	bytes.push(text.length as uint8);
	for (const byte of text.asBytes()) bytes.push(byte);
}

function identity(this log: Log): uint8[] {
	let material = bytesOf("id");
	appendField(material, "abc");
	return material;
}

function sameLength(a: Readonly<Span<uint8>>, b: Readonly<Span<uint8>>): boolean { return a.length + 3 == b.length; }
function lengths(a: Readonly<Span<uint8>>, b: Readonly<Span<uint8>>): string { return `${a.length} ${b.length}`; }

const c = new Client();
const four: uint8[] = [0, 0, 0, 0];
console.log(`${sameLength(c.sender, c.log.identity())} | ${lengths(four, c.log.identity())} | ${c.sender[0]},${c.sender[1]},${c.sender[2]}`);
