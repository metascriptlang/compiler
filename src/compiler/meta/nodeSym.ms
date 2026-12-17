import { Symbol, SymbolKind, BuiltinKind } from "../../ast/node";
import { installedStdPath } from "../../utils/path";

export function isMetaNodeSym(sym: Symbol | null): boolean {
	return sym != null && sym.symbolKind == SymbolKind.Class && sym.builtinKind == BuiltinKind.MetaNode;
}

export function metaNodeModulePath(stdPath: string): string {
	return stdPath + "/meta/node.ms";
}

// A class or interface declared in the macro module: the host builds its objects to the wire shape,
// which differs from the declared one, so a macro reads their fields by name.
export function isMetaWireSym(sym: Symbol | null, stdPath: string): boolean {
	return sym != null && (isMetaNodeSym(sym) || ((sym.symbolKind == SymbolKind.Class || sym.symbolKind == SymbolKind.Interface) && sym.modulePath == metaNodeModulePath(stdPath)));
}

import { makeSymbol } from "../../checker/symbol";

function nodeSymIn(builtinKind: BuiltinKind, kind: SymbolKind): Symbol {
	const sym = makeSymbol("Node", kind, null, false);
	sym.builtinKind = builtinKind;
	return sym;
}

test "the macro Node is the class std/meta tags as MetaNode, not any class spelled Node" {
	assert isMetaNodeSym(nodeSymIn(BuiltinKind.MetaNode, SymbolKind.Class));
	assert !isMetaNodeSym(nodeSymIn(BuiltinKind.None, SymbolKind.Class));
	assert !isMetaNodeSym(nodeSymIn(BuiltinKind.MetaNode, SymbolKind.Function));
	assert !isMetaNodeSym(null);
}

test "a class of the macro module is a wire class, one of another module is not" {
	const std = installedStdPath();
	const inMeta = nodeSymIn(BuiltinKind.None, SymbolKind.Class);
	inMeta.modulePath = metaNodeModulePath(std);
	assert isMetaWireSym(inMeta, std);
	const lookalike = nodeSymIn(BuiltinKind.None, SymbolKind.Class);
	lookalike.modulePath = "/app/std/meta/node.ms";
	assert !isMetaWireSym(lookalike, std);
	const iface = nodeSymIn(BuiltinKind.None, SymbolKind.Interface);
	iface.modulePath = metaNodeModulePath(std);
	assert isMetaWireSym(iface, std);
	iface.symbolKind = SymbolKind.Function;
	assert !isMetaWireSym(iface, std);
	assert !isMetaWireSym(nodeSymIn(BuiltinKind.None, SymbolKind.Class), std);
	assert !isMetaWireSym(null, std);
	const elsewhere = nodeSymIn(BuiltinKind.None, SymbolKind.Class);
	elsewhere.modulePath = metaNodeModulePath("/elsewhere/std");
	assert isMetaWireSym(elsewhere, "/elsewhere/std") && !isMetaWireSym(elsewhere, std);
}
