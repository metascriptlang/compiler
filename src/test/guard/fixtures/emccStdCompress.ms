// std/compress deflate and inflate round-trip a text longer than their 32 KiB staging buffer and window.
import { Buffer } from "std/core/buffer";
import { gzip } from "std/compress/deflate";
import { gunzip } from "std/compress/inflate";

const text = "abcdefghij".repeat(10000);
const back = try gunzip(
	try gzip(text) catch Buffer.alloc(0),
) catch Buffer.fromString("gunzip failed", "utf8");
console.log(`${back.length} ${back.asString() == text}`);
