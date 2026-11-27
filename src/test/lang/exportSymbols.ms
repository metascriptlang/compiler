@exportName("namedExportAnswer")

function localAnswer(): int32 { return 42; }

@exportName

export function bareExportAnswer(): int32 { return 7; }

@exportName("namedExportAdd")

function localAdd(value: int32): int32 { return value + 9; }

extern function namedExportAnswer(): int32;

extern function namedExportAdd(value: int32): int32;

test "exportSymbols: explicit and bare export names bind executable symbols with their declared signatures" {
	assert namedExportAnswer() == 42;
	assert bareExportAnswer() == 7;
	assert namedExportAdd(3) == 12;
	assert namedExportAdd(-9) == 0;
}

@exportName("namedExportTally")

let tally: int32 = 5;

@threadLocal @exportName("namedExportMark")

let mark: int32;

extern let namedExportTally: int32;

@threadLocal extern let namedExportMark: int32;

test "exportSymbols: an exported let and @threadLocal let are the storage an extern let of their C name binds" {
	assert namedExportTally == 5;
	tally = 9;
	assert namedExportTally == 9;
	namedExportTally = 11;
	assert tally == 11;
	mark = 3;
	assert namedExportMark == 3;
	namedExportMark = 4;
	assert mark == 4;
}
