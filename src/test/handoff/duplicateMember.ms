// Checker: a name in a class, actor, interface or struct body names one member; a second declaration is refused where it is written

import { strictErrorCount, checkSource } from "./helpers";
import { Severity } from "../../checker/context";
import { refusedOnEveryBackend } from "../helpers";

// "line:column message" of every error, so a pin states where the refusal points.
function errorsOf(src: string): string[] {
	const ctx = checkSource(src);
	const out: string[] = [];
	if (ctx == null) {
		out.push("parse failed");
		return out;
	}
	for (const e of ctx.errors) {
		if (e.severity == Severity.Error) out.push(`${e.line}:${e.column} ${e.message}`);
	}
	return out;
}

function refusedOnce(src: string, expected: string): boolean {
	const got = errorsOf(src);
	if (got.length == 1 && got[0] == expected) return true;
	console.log(`expected [${expected}], got [${got.join(" | ")}]`);
	return false;
}

test "a field declared twice is refused at the second, naming the first" {
	assert refusedOnce("class A {\n\tx: int32 = 1;\n\tx: int32 = 2;\n}\nconsole.log(new A().x);",
		"3:2 Duplicate identifier 'x': class 'A' already declares field 'x' at line 2");
	assert refusedOnce("class A {\n\ta: string | null = null;\n\tb: int32 = 0;\n\ta: string = \"\";\n}\nconsole.log(new A().b);",
		"4:2 Duplicate identifier 'a': class 'A' already declares field 'a' at line 2");
}

test "a field and a method of one name are refused in either order" {
	assert refusedOnce("class A {\n\tf(): int32 { return 1; }\n\tf: int32 = 2;\n}",
		"3:2 Duplicate identifier 'f': class 'A' already declares method 'f' at line 2");
	assert refusedOnce("class A {\n\tf: int32 = 2;\n\tf(): int32 { return 1; }\n}",
		"3:2 Duplicate identifier 'f': class 'A' already declares field 'f' at line 2");
	assert refusedOnce("class A {\n\tconstructor(public f: int32) {}\n\tf(): int32 { return 1; }\n}",
		"3:2 Duplicate identifier 'f': class 'A' already declares field 'f' at line 2");
}

test "a method and an accessor of one name are refused in either order" {
	assert refusedOnce("class A {\n\tx(): int32 { return 1; }\n\tget x(): int32 { return 2; }\n}",
		"3:6 Duplicate identifier 'x': class 'A' already declares method 'x' at line 2");
	assert refusedOnce("class A {\n\tget x(): int32 { return 2; }\n\tx(): int32 { return 1; }\n}",
		"3:2 Duplicate identifier 'x': class 'A' already declares accessor 'x' at line 2");
}

test "static members share one table" {
	assert refusedOnce("class A {\n\tstatic x: int32 = 1;\n\tstatic x: int32 = 2;\n}\nconsole.log(A.x);",
		"3:9 Duplicate identifier 'x': class 'A' already declares static field 'x' at line 2");
	assert refusedOnce("class A {\n\tstatic f(): int32 { return 1; }\n\tstatic f: int32 = 2;\n}",
		"3:9 Duplicate identifier 'f': class 'A' already declares static method 'f' at line 2");
}

test "a generic class and an actor are refused the same way" {
	assert refusedOnce("class B<T> {\n\tv: T;\n\tv: T;\n\tconstructor(t: T) { this.v = t; }\n}\nconsole.log(new B<int32>(3).v);",
		"3:2 Duplicate identifier 'v': class 'B' already declares field 'v' at line 2");
	assert refusedOnce("actor A {\n\tx: int32 = 1;\n\tx: int32 = 2;\n}",
		"3:2 Duplicate identifier 'x': actor 'A' already declares field 'x' at line 2");
}

test "an own field repeated in a subclass is a duplicate, not a redefinition of the parent's" {
	assert refusedOnce("class P { p: int32 = 0; }\nclass A extends P {\n\tx: int32 = 1;\n\tx: int32 = 2;\n}",
		"4:2 Duplicate identifier 'x': class 'A' already declares field 'x' at line 3");
}

test "an interface or struct field declared twice is refused at the second" {
	assert refusedOnce("interface I {\n\tz: int32;\n\tz: int32;\n}",
		"3:2 Duplicate identifier 'z': interface 'I' already declares field 'z' at line 2");
	assert refusedOnce("struct S {\n\tx: int32;\n\tx: int32;\n}",
		"3:2 Duplicate identifier 'x': struct 'S' already declares field 'x' at line 2");
}

test "every shape is refused on C, JS and the Raiser" {
	assert refusedOnEveryBackend("class A {\n\tx: int32 = 1;\n\tx: int32 = 2;\n}\nconsole.log(new A().x);", "Duplicate identifier 'x'") == "";
	assert refusedOnEveryBackend("class A {\n\tf: int32 = 2;\n\tf(): int32 { return 1; }\n}\nconsole.log(new A().f);", "Duplicate identifier 'f'") == "";
	assert refusedOnEveryBackend("class A {\n\tx(): int32 { return 1; }\n\tget x(): int32 { return 2; }\n}\nconsole.log(new A().x);", "Duplicate identifier 'x'") == "";
	assert refusedOnEveryBackend("class A {\n\tstatic x: int32 = 1;\n\tstatic x: int32 = 2;\n}\nconsole.log(A.x);", "Duplicate identifier 'x'") == "";
	assert refusedOnEveryBackend("class B<T> {\n\tv: T;\n\tv: T;\n\tconstructor(t: T) { this.v = t; }\n}\nconsole.log(new B<int32>(3).v);", "Duplicate identifier 'v'") == "";
	assert refusedOnEveryBackend("interface I {\n\tz: int32;\n\tz: int32;\n}\nconst i: I = { z: 1 };\nconsole.log(i.z);", "Duplicate identifier 'z'") == "";
}

test "accessor pairs, overloads and a static beside an instance member stay legal" {
	assert strictErrorCount("class A {\n\tprivate _x: int32 = 1;\n\tget x(): int32 { return this._x; }\n\tset x(v: int32) { this._x = v; }\n}\nconst a = new A();\na.x = 5;\nconsole.log(a.x);") == 0;
	assert strictErrorCount("class A {\n\tf(x: int32): int32;\n\tf(x: string): int32;\n\tf(x: int32 | string): int32 { return 1; }\n}\nconsole.log(new A().f(1));") == 0;
	assert strictErrorCount("class A {\n\tf(x: int32): int32 { return 1; }\n\tf(x: string): int32 { return 2; }\n}\nconsole.log(new A().f(1));") == 0;
	assert strictErrorCount("class A {\n\tstatic x: int32 = 1;\n\tx: int32 = 2;\n}\nconsole.log(A.x + new A().x);") == 0;
	assert strictErrorCount("class A {\n\tstatic f: int32 = 1;\n\tf(): int32 { return 2; }\n}\nconsole.log(A.f + new A().f());") == 0;
	assert strictErrorCount("class A {\n\tstatic f(): int32 { return 1; }\n\tf(): int32 { return 2; }\n}\nconsole.log(A.f() + new A().f());") == 0;
}
