// @serial
// @stdout: plain=begin;helper;end;
// @stdout: chain=7
// @stdout: before-await=5 after-await=5
// @stdout: card=1
// @stdout: interleave=a1;a2;
// @stdout: log=a1;a2;outside;
// @exit: 0
// note: a call through `this` in an actor's own method runs the callee's body in the caller's turn, with no message and no reply: in a plain method, in a suspending one before and after its await, down a chain and in front of a closure parameter. A call from outside still posts to the mailbox and waits for the running method. Old compiler: the Raiser stops with `internal: actor self-call '.peer' has no _impl handler`
actor Tape {
	log: string = "";
	note(s: string): void {
		this.log = this.log + s + ";";
	}
	plain(): string {
		this.log = "begin;";
		this.note("helper");
		this.log = this.log + "end;";
		return this.log;
	}
	c(): int32 {
		return 5;
	}
	b(): int32 {
		return this.c() + 1;
	}
	a(): int32 {
		return this.b() + 1;
	}
	value(): int32 {
		return 5;
	}
	suspending(): string {
		const before = this.value();
		await sleepAsync(5);
		const after = this.value();
		return `before-await=${before} after-await=${after}`;
	}
	takeReply(f: Sendable<() => int32>): int32 {
		const x = await this.peer();
		return f() + x - x;
	}
	peer(): int32 {
		return 0;
	}
	long(): string {
		this.log = "";
		this.note("a1");
		await sleepAsync(20);
		this.note("a2");
		return this.log;
	}
	get(): string {
		return this.log;
	}
}

const t = new Tape();
console.log(`plain=${await t.plain()}`);
console.log(`chain=${await t.a()}`);
console.log(await t.suspending());
const n: int32 = 1;
console.log(`card=${await t.takeReply(() => n)}`);
const first = t.long();
t.note("outside");
console.log(`interleave=${await first}`);
console.log(`log=${await t.get()}`);
