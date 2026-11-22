// JavaScript Codegen — actor mailbox runtime

import { JSGenerator } from "./emit";

const RUNTIME = "function msActorRt() {\n"
	+ "  return globalThis.__msActorRt || (globalThis.__msActorRt = (() => {\n"
	+ "    const noproc = () => new globalThis.Error(\"noproc\");\n"
	+ "    const isThenable = (r) => r !== null && typeof r === \"object\" && typeof r.then === \"function\";\n"
	+ "    function live(a) {\n"
	+ "      const g = globalThis.__msActors;\n"
	+ "      return g !== void 0 && g.live.get(a.pid) === a;\n"
	+ "    }\n"
	+ "    function take(a) {\n"
	+ "      let q = a.__msq;\n"
	+ "      if (a.__msh >= 4096 && a.__msh * 2 >= q.length) { q = a.__msq = q.slice(a.__msh); a.__msh = 0; }\n"
	+ "      const m = q[a.__msh];\n"
	+ "      q[a.__msh++] = void 0;\n"
	+ "      return m;\n"
	+ "    }\n"
	+ "    const later = (f) => typeof globalThis.setImmediate === \"function\" ? globalThis.setImmediate(f) : globalThis.Promise.resolve().then(() => globalThis.setTimeout(f, 0));\n"
	+ "    const lending = (a) => a.__msLent !== void 0 && a.__msLent.size > 0;\n"
	+ "    function lend(a) {\n"
	+ "      const e = { call: a.__msCall };\n"
	+ "      (a.__msLent || (a.__msLent = new globalThis.Set())).add(e);\n"
	+ "      return () => { later(() => { a.__msLent.delete(e); wake(a); }); };\n"
	+ "    }\n"
	+ "    function holds(a, by, key, job) {\n"
	+ "      if (!lending(a)) return false;\n"
	+ "      for (const e of a.__msLent) if (e.call === by) return false;\n"
	+ "      const held = a.__msHeld || (a.__msHeld = []);\n"
	+ "      if (!held.some((h) => h.key === key)) held.push({ key, job });\n"
	+ "      return true;\n"
	+ "    }\n"
	+ "    function wake(a) {\n"
	+ "      if (lending(a)) return;\n"
	+ "      const held = a.__msHeld;\n"
	+ "      if (held !== void 0 && held.length > 0) {\n"
	+ "        const h = held.shift();\n"
	+ "        if (held.length > 0 || a.__msPumpHeld) later(() => wake(a));\n"
	+ "        if (live(a)) h.job();\n"
	+ "        return;\n"
	+ "      }\n"
	+ "      if (a.__msPumpHeld) { a.__msPumpHeld = false; pump(a); }\n"
	+ "    }\n"
	+ "    function pump(a) {\n"
	+ "      while (a.__msh < a.__msq.length) {\n"
	+ "        if (lending(a)) { a.__msPumpHeld = true; return; }\n"
	+ "        const m = take(a);\n"
	+ "        if (!live(a)) { m.fail(); continue; }\n"
	+ "        let r;\n"
	+ "        const g = globalThis.__msActors, prev = g.cur, prevNext = g.curNext;\n"
	+ "        g.cur = a;\n"
	+ "        g.curNext = g.next;\n"
	+ "        a.__msCall = a.__msCalls = (a.__msCalls || 0) + 1;\n"
	+ "        try { r = m.run(); } catch (e) { globalThis.queueMicrotask(() => pump(a)); throw e; } finally { g.cur = prev; g.curNext = prevNext; }\n"
	+ "        if (isThenable(r)) {\n"
	+ "          r.then(() => pump(a), (e) => { pump(a); throw e; });\n"
	+ "          return;\n"
	+ "        }\n"
	+ "      }\n"
	+ "      a.__msq.length = 0;\n"
	+ "      a.__msh = 0;\n"
	+ "      a.__msBusy = false;\n"
	+ "    }\n"
	+ "    function post(a, run, fail) {\n"
	+ "      if (!live(a)) return false;\n"
	+ "      if (a.__msq === void 0) { a.__msq = []; a.__msh = 0; }\n"
	+ "      a.__msq.push({ run, fail });\n"
	+ "      if (!a.__msBusy) { a.__msBusy = true; globalThis.queueMicrotask(() => pump(a)); }\n"
	+ "      return true;\n"
	+ "    }\n"
	+ "    function send(a, f) { post(a, f, () => {}); }\n"
	+ "    function call(a, f) {\n"
	+ "      return new globalThis.Promise((res, rej) => {\n"
	+ "        const run = () => {\n"
	+ "          let r;\n"
	+ "          try { r = f(); } catch (e) { rej(e); return void 0; }\n"
	+ "          if (isThenable(r)) return r.then(res, rej);\n"
	+ "          res(r);\n"
	+ "          return void 0;\n"
	+ "        };\n"
	+ "        if (!post(a, run, () => rej(noproc()))) rej(noproc());\n"
	+ "      });\n"
	+ "    }\n"
	+ "    function scope() {\n"
	+ "      const g = globalThis.__msActors, a = g !== void 0 ? g.cur : void 0;\n"
	+ "      if (a === void 0 || g.next !== g.curNext) return null;\n"
	+ "      return { a, call: a.__msCall, on: true, prev: { cur: a, curNext: g.curNext, call: a.__msCall } };\n"
	+ "    }\n"
	+ "    function enter(sc) {\n"
	+ "      const g = globalThis.__msActors, a = sc.a;\n"
	+ "      sc.prev = { cur: g.cur, curNext: g.curNext, call: a.__msCall };\n"
	+ "      g.cur = a;\n"
	+ "      g.curNext = g.next;\n"
	+ "      a.__msCall = sc.call;\n"
	+ "      sc.on = true;\n"
	+ "    }\n"
	+ "    function leave(sc) {\n"
	+ "      if (!sc.on) return;\n"
	+ "      sc.on = false;\n"
	+ "      const g = globalThis.__msActors, p = sc.prev;\n"
	+ "      g.cur = p.cur;\n"
	+ "      g.curNext = p.curNext;\n"
	+ "      sc.a.__msCall = p.call;\n"
	+ "    }\n"
	+ "    function scopeOut(sc, v) {\n"
	+ "      if (sc === null) return v;\n"
	+ "      leave(sc);\n"
	+ "      return globalThis.Promise.resolve(v).then((x) => ({ ok: true, x }), (e) => ({ ok: false, x: e }));\n"
	+ "    }\n"
	+ "    function scopeIn(sc, r) {\n"
	+ "      if (sc === null) return r;\n"
	+ "      enter(sc);\n"
	+ "      if (!r.ok) throw r.x;\n"
	+ "      return r.x;\n"
	+ "    }\n"
	+ "    function scopeEnd(sc) { if (sc !== null) leave(sc); }\n"
	+ "    function stamp(f) {\n"
	+ "      const sc = scope();\n"
	+ "      if (sc === null || typeof f !== \"function\") return f;\n"
	+ "      sc.on = false;\n"
	+ "      return function () {\n"
	+ "        const on = sc.on;\n"
	+ "        if (!on) enter(sc);\n"
	+ "        try { return f.apply(this, arguments); } finally { if (!on) leave(sc); }\n"
	+ "      };\n"
	+ "    }\n"
	+ "    return { send, call, lend, holds, scope, scopeOut, scopeIn, scopeEnd, stamp };\n"
	+ "  })());\n"
	+ "}\n";

export const ACTOR_EXIT_STOP: string[] = [
	"var proc = globalThis.process;",
	"if (proc !== void 0 && typeof proc.on === \"function\") proc.on(\"beforeExit\", function () {",
	"\tvar g = globalThis.__msActors, stopped = 0, parked = [];",
	"\tfor (var e of g.live) {",
	"\t\tif (e[1].__msBusy) { parked.push(e[1]); continue; }",
	"\t\tg.live.delete(e[0]);",
	"\t\tstopped++;",
	"\t\tif (typeof e[1].onTerminate === \"function\") e[1].onTerminate(1);",
	"\t}",
	"\tif (stopped > 0) { globalThis.setImmediate(function () {}); return; }",
	"\tfor (var a of parked) {",
	"\t\tif (typeof a.onTerminate !== \"function\") continue;",
	"\t\tproc.stderr.write(\"Warning: Detected unsettled await in actor \" + a.constructor[\"metascript.typeDisplayName\"] + \" at exit: its onTerminate cannot run\\n\");",
	"\t\tproc.exitCode = 13;",
	"\t}",
	"});",
];

export function useActorRuntime(gen: JSGenerator): void {
	if (!gen.helpers.actorRuntime) {
		gen.helpers.actorRuntime = true;
		gen.staticSlots.push(RUNTIME);
	}
}
