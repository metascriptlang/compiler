// @stdout: local true | field true | array 2 | nullable true false | cycle 1 | end
// @skip-js: binds libc's malloc, calloc and free
// @skip-raiser: the Raiser VM calls no libc allocator
extern class Block { }
extern function malloc(size: uint64): Block;
extern function calloc(count: uint64, size: uint64): Block | null;
extern function free(b: Block): void;
class Holder { b: Block; constructor(b: Block) { this.b = b; } }
class Ring { next: Ring | null = null; b: Block; constructor(b: Block) { this.b = b; } }
function tryAlloc(size: uint64): Block | null { return size == 0 ? null : calloc(1, size); }
function ring(b: Block): int32 {
	const first = new Ring(b);
	const second = new Ring(b);
	first.next = second;
	second.next = first;
	return first.next === second ? 1 : 0;
}
function main(): void {
	const b = malloc(16);
	const h = new Holder(b);
	const all: Block[] = [b, malloc(8)];
	const some = tryAlloc(8);
	const none = tryAlloc(0);
	console.log(`local ${b !== null} | field ${h.b === b} | array ${all.length} | nullable ${some != null} ${none != null} | cycle ${ring(b)} | end`);
	if (some != null) free(some);
	free(all[1]);
	free(b);
}
main();
