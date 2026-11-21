// @stdout: one ran
// @stdout: async ran
// @stdout: actor 1
// @stdout: done 3
// @exit: 0
// note: `void e` in statement position evaluates e and discards its value, a call, an async call, an actor call and a variable alike (old compiler on C: `(void(x))`, which clang reads as a type name)

let n: int32 = 3;
function one(): int32 { console.log("one ran"); return 1; }
async function later(): Promise<int32> { console.log("async ran"); return 2; }

actor A {
	hits: int32 = 0;
	one(): int32 { this.hits += 1; return 1; }
	read(): int32 { return this.hits; }
}

void one();
void later();
const a = new A();
void a.one();
console.log(`actor ${await a.read()}`);
void n;
console.log(`done ${n}`);
