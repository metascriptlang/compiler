// @skip-js: the write is made by a C function
// @skip-raiser: the write is made by a C function the Raiser VM cannot call
// @stdout: vec 225,65,66 shared 225,65,66 field 225,65,66 n=3
@include("stdint.h");
@include("stddef.h");
when (c) {
	@emit("static int32_t fillPrefixed(const uint8_t *source, size_t source_len, uint8_t *buf, size_t buf_len) { if (buf_len < source_len + 1) return -1; buf[0] = 0xE1; for (size_t i = 0; i < source_len; i++) buf[i + 1] = source[i]; return (int32_t)(source_len + 1); }");
}

extern function fillPrefixed(source: Readonly<Span<uint8>>, buf: Span<uint8>): int32;

function filled(text: string, buf: Span<uint8>): int32 {
	const source: Vec<uint8> = [...text.asBytes()];
	return fillPrefixed(source, buf);
}

class Holder {
	buf: Vec<uint8> = new Array(8);
}

let vec: Vec<uint8> = new Array(8);
const n = filled("AB", vec);
let shared: uint8[] = new Array(8);
filled("AB", shared);
const h = new Holder();
filled("AB", h.buf);
console.log(`vec ${vec[0]},${vec[1]},${vec[2]} shared ${shared[0]},${shared[1]},${shared[2]} field ${h.buf[0]},${h.buf[1]},${h.buf[2]} n=${n}`);
