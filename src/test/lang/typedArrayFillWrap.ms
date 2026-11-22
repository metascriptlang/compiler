const probes: number[] = [0, 1, 255, 256, 257, -1, -256, -257, 3.9, -3.9, 255.99, 256.5, NaN, Infinity, -Infinity, 1e20, 9007199254740992, -9007199254740992, 9007199254740994, 4294967296, 4294967297, -4294967297, 65535.5, 4294967295.9, 4294967296.5, -0.5];

function row(values: Readonly<number[]>): string { return values.join(","); }

test "fill wraps a number to a Uint8Array element as ToUint8 does" {
	const seen: number[] = [];
	for (const v of probes) { const a = new Uint8Array(1); a.fill(v); seen.push(a[0]); }
	assert row(seen) == "0,1,255,0,1,255,0,255,3,253,255,0,0,0,0,0,0,0,2,0,1,255,255,255,0,0";
}

test "fill wraps a number to an Int8Array element as ToInt8 does" {
	const seen: number[] = [];
	for (const v of probes) { const a = new Int8Array(1); a.fill(v); seen.push(a[0]); }
	assert row(seen) == "0,1,-1,0,1,-1,0,-1,3,-3,-1,0,0,0,0,0,0,0,2,0,1,-1,-1,-1,0,0";
}

test "fill wraps a number to a Uint16Array element as ToUint16 does" {
	const seen: number[] = [];
	for (const v of probes) { const a = new Uint16Array(1); a.fill(v); seen.push(a[0]); }
	assert row(seen) == "0,1,255,256,257,65535,65280,65279,3,65533,255,256,0,0,0,0,0,0,2,0,1,65535,65535,65535,0,0";
}

test "fill wraps a number to a Uint32Array element as ToUint32 does" {
	const seen: number[] = [];
	for (const v of probes) { const a = new Uint32Array(1); a.fill(v); seen.push(a[0]); }
	assert row(seen) == "0,1,255,256,257,4294967295,4294967040,4294967039,3,4294967293,255,256,0,0,0,1661992960,0,0,2,0,1,4294967295,65535,4294967295,0,0";
}

test "fill wraps a number to an Int32Array element as ToInt32 does" {
	const seen: number[] = [];
	for (const v of probes) { const a = new Int32Array(1); a.fill(v); seen.push(a[0]); }
	assert row(seen) == "0,1,255,256,257,-1,-256,-257,3,-3,255,256,0,0,0,1661992960,0,0,2,0,1,-1,65535,-1,0,0";
}

test "Buffer fill wraps its value and fills only start..end" {
	const b = Buffer.alloc(6);
	b.fill(300.7, 1, 5);
	assert row([b[0], b[1], b[2], b[3], b[4], b[5]]) == "0,44,44,44,44,0";
}
