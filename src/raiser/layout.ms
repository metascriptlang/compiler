export enum MemKind { Block, I8, I16, I32, I64, U8, U16, U32, U64, F32, F64, Ptr }

export const CELL_HEADER_SIZE: int32 = 24;

export interface VmSlot {
	name: string;
	offset: int32;
	kind: MemKind;
}

export interface VmLayout {
	size: int32;
	align: int32;
	kind: MemKind;
	header: int32;
	slots: VmSlot[];
}

// Where the fields of one class sit in its cell: byte offset from the cell address, the width and kind each is read in, and the cell's size.
// A field with a nonzero extent is a struct held in the cell itself, `extent` bytes from its offset; each offset of `held`
// inside an extent is a string handle the cell counts.
export interface VmPlacement {
	offsets: int32[];
	mems: MemKind[];
	maybePresent: int32[];
	extents: int32[];
	held: int32[];
	size: int32;
}

export const NOT_MAYBE: int32 = -1;

export function noMaybeFields(count: number): int32[] {
	const offsets: int32[] = [];
	for (let i = 0; i < count; i += 1) offsets.push(NOT_MAYBE);
	return offsets;
}

export function noExtents(count: number): int32[] {
	const extents: int32[] = [];
	for (let i = 0; i < count; i += 1) extents.push(0);
	return extents;
}
