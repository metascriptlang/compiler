// @stdout: ,Zg==,Zm8=,Zm9v,Zm9vYg==,Zm9vYmE=,Zm9vYmFy
// @stdout: ,Zg,Zm8,Zm9v,Zm9vYg,Zm9vYmE,Zm9vYmFy
// @stdout: +/+/ -_-_ fbffbf fbffbf
// @stdout: 666f6f666f6f 66 666f6f
// @stdout: 0:0:0:ok:ok 1:2112308:2196:ok:ok 2:2115315:68234:ok:ok 3:2115371:2115371:ok:ok 4:3677498733:2032874765:ok:ok 47:3484258682:1822269073:ok:ok 48:3484258801:655766595:ok:ok 49:970359741:3126474093:ok:ok 50:970361787:2431416498:ok:ok 95:3814910805:988596186:ok:ok 96:3814910908:581710858:ok:ok 97:1550385181:678387851:ok:ok 98:1550386266:3850154293:ok:ok 191:1720426210:2395381871:ok:ok 192:1720426320:1242394140:ok:ok 193:3997449870:4234831418:ok:ok 194:3997380802:2430754399:ok:ok 1000:4040044297:2133586227:ok:ok
function crc(text: string): number { let h: number = 0; for (let i = 0; i < text.length; i++) h = (h * 31 + text.charCodeAt(i)) % 4294967296; return h; }
function pattern(n: int32): Buffer { const b = Buffer.alloc(n); for (let i = 0; i < n; i++) b.fill((i * 37 + 11) % 256, i, i + 1); return b; }

const plain = ["", "f", "fo", "foo", "foob", "fooba", "foobar"];
let std = "";
let url = "";
for (const p of plain) { const b = Buffer.fromString(p, "utf8"); std += b.toBase64() + ","; url += b.toStringEncoded("base64url", 0, b.length) + ","; }
console.log(std.slice(0, std.length - 1));
console.log(url.slice(0, url.length - 1));

const high = Buffer.alloc(3);
high.fill(251, 0, 1);
high.fill(255, 1, 2);
high.fill(191, 2, 3);
console.log(high.toBase64() + " " + high.toStringEncoded("base64url", 0, 3) + " " + Buffer.fromString("+/+/", "base64").toHex() + " " + Buffer.fromString("-_-_", "base64url").toHex());

console.log(Buffer.fromString("Zm9v!Zm9v", "base64").toHex() + " " + Buffer.fromString("Zg==Zm9v", "base64").toHex() + " " + Buffer.fromString("Zm9v\nZm9v", "base64").slice(0, 3).toHex());

let sizes = "";
for (const n of [0, 1, 2, 3, 4, 47, 48, 49, 50, 95, 96, 97, 98, 191, 192, 193, 194, 1000]) {
	const b = pattern(n);
	const text = b.toBase64();
	const back = Buffer.fromString(text, "base64");
	const urlText = b.toStringEncoded("base64url", 0, b.length);
	sizes += n.toString() + ":" + crc(text).toString() + ":" + crc(urlText).toString() + ":" + (back.toHex() == b.toHex() ? "ok" : "bad") + ":" + (Buffer.fromString(urlText, "base64url").toHex() == b.toHex() ? "ok" : "bad") + " ";
}
console.log(sizes.trim());
