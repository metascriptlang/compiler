// Keep field grammar with row-to-AST handoff checks: --tests-in-dir selects modules.
// Use this focused native entry beside constructorSymbolIdentity/staticSymbolIdentity.
import {
	PackReader, RowWriter, RowReader, startRow, dec, flag, enqNode, enqSym,
	enqType, closeOver, emitObjectRows, readObjectRow, linkTypesAndSymbols,
	linkNodes,
} from "../../checker/rowCodec";
import {
	NodeKind, NodeData, SymbolKind, SymbolState, TypeKind, createNodeAt, makeLoc,
} from "../../ast/node";
import { makeSymbolState } from "../../checker/symbol";
import { emptyType } from "../../checker/types";
import { UnitIn, row, getI32, close } from "../../checker/stdUnit";

function fieldReader(field: string): PackReader {
	const rd = new PackReader(`Q\t${field}\n`);
	rd.startRow();
	return rd;
}

function readLines(lines: string[], r: RowReader): boolean {
	const rd = new PackReader(lines.join("\n"));
	for (let tag = rd.startRow(); tag >= 0; tag = rd.startRow()) {
		if (!r.readObjectRow(tag, rd) || rd.bad) return false;
	}
	return r.linkTypesAndSymbols() && r.linkNodes(rd);
}

function writtenLines(w: RowWriter): string[] {
	w.closeOver();
	const lines: string[] = [];
	w.emitObjectRows(lines);
	return lines;
}

test "artifact scalars: signed fields keep both int32 boundaries" {
	for (const value of [-2147483648 as int32, 2147483647 as int32]) {
		const rd = fieldReader(`${value}`);
		assert rd.dec() == value && !rd.bad;
	}
}

test "artifact scalars: signed fields reject values outside int32" {
	for (const field of ["-2147483649", "2147483648", "4294967296"]) {
		const rd = fieldReader(field);
		rd.dec();
		assert rd.bad, field;
	}
}

test "artifact scalars: boolean fields keep zero and one distinct" {
	const no = fieldReader("0");
	assert !no.flag() && !no.bad;
	const yes = fieldReader("1");
	assert yes.flag() && !yes.bad;
}

test "artifact scalars: boolean fields reject values other than zero or one" {
	for (const field of ["", "2", "-1", "q", "00", "01", "1q"]) {
		const rd = fieldReader(field);
		rd.flag();
		assert rd.bad, field;
	}
}

test "artifact scalars: node headers reject wide signed fields" {
	const w = new RowWriter();
	w.enqNode(createNodeAt(NodeKind.BooleanLiteral,
		{ boolValue: true } as NodeData, makeLoc(1, 1)));
	const lines = writtenLines(w);
	assert lines.length == 1;
	for (const column of [4, 5, 6, 7, 8, 9, 10, 14, 18, 2]) {
		const fields = lines[0].split("\t");
		fields[column] = "4294967295";
		assert !readLines([fields.join("\t")], new RowReader()), `${column}`;
	}
}

test "artifact scalars: symbol headers reject wide signed fields" {
	const w = new RowWriter();
	w.enqSym(makeSymbolState("value", SymbolKind.Variable, null, false,
		SymbolState.Checked), true);
	const lines = writtenLines(w);
	assert lines.length == 1;
	for (const column of [5, 6, 7, 8, 9, 10, 11, 12, 2, 3]) {
		const fields = lines[0].split("\t");
		fields[column] = "4294967296";
		assert !readLines([fields.join("\t")], new RowReader()), `${column}`;
	}
}

test "artifact scalars: type flags reject values outside uint32" {
	const t = emptyType();
	t.kind = TypeKind.Struct;
	const w = new RowWriter();
	w.enqType(t);
	const lines = writtenLines(w);
	assert lines.length == 1;
	for (const value of ["-1", "4294967296"]) {
		const fields = lines[0].split("\t");
		fields[3] = value;
		assert !readLines([fields.join("\t")], new RowReader()), value;
	}
}

test "artifact scalars: symbol roots reject malformed boolean fields" {
	const w = new RowWriter();
	w.enqSym(makeSymbolState("value", SymbolKind.Variable, null, false,
		SymbolState.Checked), true);
	const lines = writtenLines(w);
	assert lines.length == 1;
	const fields = lines[0].split("\t");
	fields[13] = "2";
	assert !readLines([fields.join("\t")], new RowReader());
}

test "artifact scalars: malformed booleans cannot become false literals" {
	const w = new RowWriter();
	w.enqNode(createNodeAt(NodeKind.BooleanLiteral,
		{ boolValue: true } as NodeData, makeLoc(1, 1)));
	const lines = writtenLines(w);
	assert lines.length == 1;
	for (const value of ["2", "q", "01"]) {
		const fields = lines[0].split("\t");
		fields[fields.length - 1] = value;
		assert !readLines([fields.join("\t")], new RowReader()), value;
	}
}

test "artifact scalars: unit fields keep both int32 boundaries" {
	for (const value of [-2147483648 as int32, 2147483647 as int32]) {
		const u = new UnitIn(`Q\t${value}\n`);
		assert u.row("Q");
		assert u.getI32() == value;
		u.close();
		assert u.problem == "";
	}
}

test "artifact scalars: invalid unit int32 fields miss before narrowing" {
	for (const field of ["-2147483649", "2147483648", "4294967296"]) {
		const u = new UnitIn(`Q\t${field}\n`);
		assert u.row("Q");
		const value = u.getI32();
		u.close();
		assert value == 0 && u.problem != "", field;
	}
}
