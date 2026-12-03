/**
 * IP addresses as their network-order bytes: IPv4 dotted-quad text and IPv6 text
 * (RFC 4291 section 2.2) in, RFC 5952 text out. Portable to every backend; the
 * sockets that dial an address are std/net's C module.
 */

/** An IPv4 or IPv6 address: 4 or 16 bytes, built only by `parseIp` and `ipFromBytes`. */
export struct IpAddress {
	private octets: Vec<uint8>;
}

/** 4 for an IPv4 address, 6 for an IPv6 one, as Node's `family`. */
export function family(this address: IpAddress): 4 | 6 {
	return address.octets.length == 4 ? 4 : 6;
}

/** A copy of the address's 4 or 16 bytes, in network order. */
export function bytes(this address: IpAddress): uint8[] {
	const out: uint8[] = [];
	for (const octet of address.octets) out.push(octet);
	return out;
}

/** `bytes` as an address; any length but 4 or 16 is refused. */
export function ipFromBytes(bytes: Readonly<Span<uint8>>): Result<IpAddress, string> {
	if (bytes.length != 4 && bytes.length != 16) {
		return Result.err(`an IP address has 4 or 16 bytes, not ${bytes.length}`);
	}
	let octets: Vec<uint8> = [];
	for (const octet of bytes) octets.push(octet);
	return Result.ok({ octets });
}

/**
 * IPv4 dotted-quad or IPv6 text as an address. An IPv4 octet with a leading
 * zero, an IPv6 zone (`%eth0`) and every other malformed text are refused with
 * the reason.
 */
export function parseIp(text: string): Result<IpAddress, string> {
	const parsed = text.includes(":") ? ip6Octets(text) : ip4Octets(text);
	if (!parsed.ok) {
		return Result.err(`invalid IP address "${text}": ${parsed.error}`);
	}
	return Result.ok({ octets: parsed.value });
}

/** RFC 5952 text: lowercase, the longest zero run compressed, `::ffff:a.b.c.d` when IPv4-mapped. */
export function toString(this address: IpAddress): string {
	const octets = address.octets;
	if (octets.length == 4) return dottedQuad(octets, 0);
	if (isIp4Mapped(octets)) return "::ffff:" + dottedQuad(octets, 12);
	const groups: int32[] = [];
	for (let i = 0; i < 8; i++) {
		groups.push(((octets[2 * i] as int32) << 8) | (octets[2 * i + 1] as int32));
	}
	let runAt = -1;
	let runLength = 1;
	let i = 0;
	while (i < 8) {
		if (groups[i] != 0) {
			i += 1;
			continue;
		}
		let end = i;
		while (end < 8 && groups[end] == 0) end += 1;
		if (end - i > runLength) {
			runAt = i;
			runLength = end - i;
		}
		i = end;
	}
	if (runAt < 0) return hexGroups(groups, 0, 8);
	return hexGroups(groups, 0, runAt) + "::" +
		hexGroups(groups, runAt + runLength, 8);
}

function dottedQuad(octets: Readonly<Vec<uint8>>, at: int32): string {
	return `${octets[at]}.${octets[at + 1]}.${octets[at + 2]}.${octets[at + 3]}`;
}

function isIp4Mapped(octets: Readonly<Vec<uint8>>): boolean {
	for (let i = 0; i < 10; i++) {
		if (octets[i] != 0) return false;
	}
	return octets[10] == 0xff && octets[11] == 0xff;
}

function hexGroups(groups: Readonly<int32[]>, from: int32, to: int32): string {
	let text = "";
	for (let i = from; i < to; i++) {
		if (i > from) text += ":";
		text += groups[i].toString(16);
	}
	return text;
}

function digitOf(code: int32): int32 {
	return code >= 0x30 && code <= 0x39 ? code - 0x30 : -1;
}

function hexDigitOf(code: int32): int32 {
	if (code >= 0x30 && code <= 0x39) return code - 0x30;
	if (code >= 0x61 && code <= 0x66) return code - 0x61 + 10;
	if (code >= 0x41 && code <= 0x46) return code - 0x41 + 10;
	return -1;
}

function ip4Octets(text: string): Result<Vec<uint8>, string> {
	if (text.length == 0) return Result.err("empty text");
	let octets: Vec<uint8> = [];
	let value = 0;
	let digits = 0;
	for (let i = 0; i <= text.length; i++) {
		const code = i < text.length ? text.charCodeAt(i) as int32 : 0x2e;
		if (code == 0x2e) {
			if (digits == 0) return Result.err("an IPv4 octet is empty");
			if (octets.length == 4) return Result.err("more than four IPv4 octets");
			octets.push(value as uint8);
			value = 0;
			digits = 0;
			continue;
		}
		const digit = digitOf(code);
		if (digit < 0) {
			return Result.err(`unexpected character "${text.slice(i, i + 1)}"`);
		}
		if (digits == 1 && value == 0) {
			return Result.err("an IPv4 octet has a leading zero");
		}
		value = value * 10 + digit;
		if (value > 255) return Result.err("an IPv4 octet is above 255");
		digits += 1;
	}
	if (octets.length != 4) return Result.err("fewer than four IPv4 octets");
	return Result.ok(octets);
}

function ip6Octets(text: string): Result<Vec<uint8>, string> {
	if (text.includes("%")) return Result.err("IPv6 zone ids are not supported");
	const length = text.length as int32;
	const groups: int32[] = [];
	let compressAt = -1;
	let at = 0;
	if (text.startsWith("::")) {
		compressAt = 0;
		at = 2;
	} else if (text.startsWith(":")) {
		return Result.err("a single leading colon");
	}
	while (at < length) {
		let end = text.indexOf(":", at) as int32;
		if (end < 0) end = length;
		const piece = text.slice(at, end);
		if (piece.includes(".")) {
			if (end != length) {
				return Result.err("an IPv4 tail must end the address");
			}
			const quad = ip4Octets(piece);
			if (!quad.ok) return Result.err(quad.error);
			const tail = quad.value;
			groups.push(((tail[0] as int32) << 8) | (tail[1] as int32));
			groups.push(((tail[2] as int32) << 8) | (tail[3] as int32));
			break;
		}
		if (piece.length == 0) return Result.err("an IPv6 group is empty");
		if (piece.length > 4) {
			return Result.err("an IPv6 group has more than four hex digits");
		}
		let value = 0;
		for (let i = 0; i < piece.length; i++) {
			const digit = hexDigitOf(piece.charCodeAt(i) as int32);
			if (digit < 0) {
				return Result.err(`unexpected character "${piece.slice(i, i + 1)}"`);
			}
			value = value * 16 + digit;
		}
		groups.push(value);
		if (end == length) break;
		if (end + 1 < length && text.charCodeAt(end + 1) == 0x3a) {
			if (compressAt >= 0) return Result.err("more than one \"::\"");
			compressAt = groups.length as int32;
			at = end + 2;
		} else {
			at = end + 1;
			if (at == length) return Result.err("a trailing single colon");
		}
	}
	if (compressAt < 0 && groups.length != 8) {
		return Result.err("an IPv6 address without \"::\" needs eight groups");
	}
	if (compressAt >= 0 && groups.length > 7) {
		return Result.err("too many IPv6 groups beside \"::\"");
	}
	const tail = groups.length as int32 -
		(compressAt < 0 ? groups.length as int32 : compressAt);
	const head = groups.length as int32 - tail;
	const full: int32[] = [0, 0, 0, 0, 0, 0, 0, 0];
	for (let i = 0; i < head; i++) full[i] = groups[i];
	for (let i = 0; i < tail; i++) full[8 - tail + i] = groups[head + i];
	let octets: Vec<uint8> = [];
	for (const group of full) {
		octets.push((group >> 8) as uint8);
		octets.push((group & 0xff) as uint8);
	}
	return Result.ok(octets);
}

function roundTrip(text: string): string {
	const parsed = parseIp(text);
	return parsed.ok ? parsed.value.toString() : parsed.error;
}

function refusal(text: string): string {
	const parsed = parseIp(text);
	return parsed.ok ? "parsed" : parsed.error;
}

test "IPv4 text parses to its four bytes and prints back" {
	const parsed = parseIp("192.0.2.1");
	assert parsed.ok && parsed.value.family() == 4;
	assert parsed.value.bytes().join(",") == "192,0,2,1";
	assert roundTrip("0.0.0.0") == "0.0.0.0";
	assert roundTrip("255.255.255.255") == "255.255.255.255";
}

test "IPv6 text parses to its sixteen bytes" {
	const parsed = parseIp("2001:db8::1");
	assert parsed.ok && parsed.value.family() == 6;
	assert parsed.value.bytes().join(",") ==
		"32,1,13,184,0,0,0,0,0,0,0,0,0,0,0,1";
	const mapped = parseIp("::ffff:127.0.0.1");
	assert mapped.ok;
	assert mapped.value.bytes().join(",") == "0,0,0,0,0,0,0,0,0,0,255,255,127,0,0,1";
}

test "IPv6 prints as RFC 5952 text" {
	assert roundTrip("::") == "::";
	assert roundTrip("::1") == "::1";
	assert roundTrip("1::") == "1::";
	assert roundTrip("2001:DB8:0:0:0:0:0:1") == "2001:db8::1";
	assert roundTrip("2001:0db8::0001") == "2001:db8::1";
	assert roundTrip("2001:db8:0:0:1:0:0:1") == "2001:db8::1:0:0:1";
	assert roundTrip("2001:db8:0:1:0:0:0:1") == "2001:db8:0:1::1";
	assert roundTrip("1:0:2:3:4:5:6:7") == "1:0:2:3:4:5:6:7";
	assert roundTrip("2001:db8::8:800:200c:417a") == "2001:db8::8:800:200c:417a";
	assert roundTrip("fe80:0:0:0:0:0:0:0") == "fe80::";
}

test "an IPv4-mapped address prints its dotted tail and other embedded forms print hex" {
	assert roundTrip("::ffff:192.0.2.1") == "::ffff:192.0.2.1";
	assert roundTrip("0:0:0:0:0:ffff:c000:201") == "::ffff:192.0.2.1";
	assert roundTrip("64:ff9b::192.0.2.10") == "64:ff9b::c000:20a";
	assert roundTrip("::1.2.3.4") == "::102:304";
}

test "malformed IPv4 text is refused with its reason" {
	assert refusal("") == "invalid IP address \"\": empty text";
	assert refusal("01.2.3.4") ==
		"invalid IP address \"01.2.3.4\": an IPv4 octet has a leading zero";
	assert refusal("256.0.0.1").endsWith("an IPv4 octet is above 255");
	assert refusal("1.2.3").endsWith("fewer than four IPv4 octets");
	assert refusal("1.2.3.4.5").endsWith("more than four IPv4 octets");
	assert refusal("1..2.3").endsWith("an IPv4 octet is empty");
	assert refusal("1.2.3.4 ").endsWith("unexpected character \" \"");
	assert refusal("example.org").endsWith("unexpected character \"e\"");
}

test "malformed IPv6 text is refused with its reason" {
	assert refusal("1::2::3").endsWith("more than one \"::\"");
	assert refusal("1:2:3:4:5:6:7:8:9")
		.endsWith("an IPv6 address without \"::\" needs eight groups");
	assert refusal("1:2:3:4:5:6:7").endsWith("needs eight groups");
	assert refusal("1:2:3:4::5:6:7:8").endsWith("too many IPv6 groups beside \"::\"");
	assert refusal(":1::").endsWith("a single leading colon");
	assert refusal("1:2:3:4:5:6:7:").endsWith("a trailing single colon");
	assert refusal(":::").endsWith("an IPv6 group is empty");
	assert refusal("12345::").endsWith("more than four hex digits");
	assert refusal("::g").endsWith("unexpected character \"g\"");
	assert refusal("::1.2.3.4:5").endsWith("an IPv4 tail must end the address");
	assert refusal("::01.2.3.4").endsWith("an IPv4 octet has a leading zero");
}

test "an IPv6 zone id is refused by name" {
	assert refusal("fe80::1%eth0") ==
		"invalid IP address \"fe80::1%eth0\": IPv6 zone ids are not supported";
	assert refusal("fe80::1%4").endsWith("IPv6 zone ids are not supported");
}

test "bytes become an address only at length 4 or 16" {
	const v4 = ipFromBytes([192, 0, 2, 1]);
	assert v4.ok && v4.value.toString() == "192.0.2.1";
	const v6 = ipFromBytes([0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0xff, 0xff, 192, 0, 2, 1]);
	assert v6.ok && v6.value.toString() == "::ffff:192.0.2.1";
	const short = ipFromBytes([1, 2, 3]);
	assert !short.ok && short.error == "an IP address has 4 or 16 bytes, not 3";
	assert !ipFromBytes([]).ok;
}

test "the bytes an address hands out are a copy" {
	const parsed = parseIp("10.0.0.1");
	assert parsed.ok;
	const address = parsed.value;
	const copy = address.bytes();
	copy[0] = 192;
	assert address.toString() == "10.0.0.1";
}
