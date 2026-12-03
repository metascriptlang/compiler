// @stdout: registered: true
// @stdout: second claim of the name: false
// @stdout: the other actor resolved it: true
// @stdout: an unknown name: 0
// @stdout: after unregister: 0
// @stdout: the name is free again: true
// @stdout: namespace claim of a new name: true true
// @stdout: namespace stop reached the actor: noproc
// @exit: 0
// note: registerName, whereis and unregister called inside actor methods share one registry across
// actors, through a named import and a namespace import. JS keeps a name after its actor stops and
// lets one actor hold two names, so this run stops short of both.
import * as act from "std/actor";
import { registerName, whereis, unregister, ExitReason } from "std/actor";

actor Registrar {
	claim(name: string): boolean { return registerName(this.pid, name); }
	release(name: string): void { unregister(name); }
	claimViaNamespace(name: string): boolean { return act.registerName(this.pid, name); }
	ping(): int32 { return 1; }
}

actor Finder {
	find(name: string): int64 { return whereis(name); }
	reap(name: string): void { act.stop(act.whereis(name), ExitReason.Normal); }
}

const owner = new Registrar();
const other = new Registrar();
const finder = new Finder();
const viaNamespace = new Registrar();
console.log(`registered: ${await owner.claim("db")}`);
console.log(`second claim of the name: ${await other.claim("db")}`);
console.log(`the other actor resolved it: ${await finder.find("db") == owner.pid}`);
console.log(`an unknown name: ${await finder.find("nobody")}`);
await owner.release("db");
console.log(`after unregister: ${await finder.find("db")}`);
console.log(`the name is free again: ${await other.claim("db")}`);
console.log(`namespace claim of a new name: ${await viaNamespace.claimViaNamespace("cache")} ${await finder.find("cache") == viaNamespace.pid}`);
await finder.reap("cache");
await sleepAsync(20);
let after = "resolved";
try { await viaNamespace.ping(); } catch (e) { after = "noproc"; }
console.log(`namespace stop reached the actor: ${after}`);
