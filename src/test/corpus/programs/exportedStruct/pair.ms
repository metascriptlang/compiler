@exportName("corpusExportedPair")
export struct Pair {
	tag: uint8;
	big: int64;
	small: int32;
	flag: boolean;
}

export function pairSum(p: Pair): int64 {
	return p.tag as int64 + p.big + p.small + (p.flag ? 1000 : 0);
}
