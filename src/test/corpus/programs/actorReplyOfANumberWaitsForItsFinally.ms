// @stdout: before 5 6|raised caught late 7|after await caught late 8|flag caught late 9
import { stop, ExitReason } from "std/actor";

actor A {
	n: int32 = 5;
	inTry(raise: boolean): int32 { try { await sleepAsync(1); return this.n; } finally { this.n += 1; if (raise) throw new Error("late"); } }
	beforeTry(raise: boolean): int32 { await sleepAsync(1); try { return this.n; } finally { this.n += 1; if (raise) throw new Error("late"); } }
	flag(raise: boolean): boolean { try { await sleepAsync(1); return true; } finally { this.n += 1; if (raise) throw new Error("late"); } }
	get(): int32 { return this.n; }
}

async function outcome<T>(p: Promise<T>): Promise<string> {
	try { return `${await p}`; } catch (e) { return `caught ${(e as Error).message}`; }
}

const a = new A();
const before = `before ${await outcome(a.inTry(false))} ${await a.get()}`;
const raised = `raised ${await outcome(a.inTry(true))} ${await a.get()}`;
const after = `after await ${await outcome(a.beforeTry(true))} ${await a.get()}`;
const flag = `flag ${await outcome(a.flag(true))} ${await a.get()}`;
console.log([before, raised, after, flag].join("|"));
stop(a.pid, ExitReason.Normal);
