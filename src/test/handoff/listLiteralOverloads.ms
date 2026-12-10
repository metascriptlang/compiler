// Checker — a bracket list of lists is typed against each overload, so a tuple formal sees a tuple

import { strictErrorCount } from "./helpers";

const KIND = "enum Kind { A, B }\n";
const PAIRS = "function g(x: [string, int32][]): int32 { return x.length; }\nfunction g(x: Iterator<[string, int32]>): int32 { return 100; }\n";

test "a bracket list of tuples with enum members is typed against each overload of a function" {
	const F = KIND + "function f(x: [string, Kind][]): int32 { return x.length; }\nfunction f(x: Iterator<[string, Kind]>): int32 { return 100; }\n";
	assert strictErrorCount(F + "const n: int32 = f([[\"a\", Kind.A], [\"b\", Kind.B]]);") == 0;
}

test "a bracket list of number tuples and a constructor overload take the same path" {
	assert strictErrorCount(PAIRS + "const n: int32 = g([[\"a\", 1], [\"b\", 2]]);") == 0;
	const BOX = "class Box<K, V> {\n\tn: int32 = 0;\n\tconstructor(p: [K, V][]) { this.n = p.length; }\n\tconstructor(p: Iterator<[K, V]>) { this.n = 100; }\n}\n";
	assert strictErrorCount(KIND + BOX + "const b = new Box<string, Kind>([[\"a\", Kind.A]]);\nconst n: int32 = b.n;") == 0;
}

test "a bracket list of lists that fits no overload is still refused" {
	assert strictErrorCount(PAIRS + "const n: int32 = g([[\"a\", 1, 2]]);") > 0;
}
