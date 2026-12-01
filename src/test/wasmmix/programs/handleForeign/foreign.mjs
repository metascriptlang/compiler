import { pathToFileURL } from "node:url";
import { resolve } from "node:path";

const m = await import(pathToFileURL(resolve(process.argv[2])).href);

function attempt(label, call) {
	try {
		console.log(`${label}: ok ${String(call())}`);
	} catch (e) {
		console.log(`${label}: ${e.name}: ${e.message}`);
	}
}

const h = m.make(3);
const o = h.ptr.object();
attempt("method", () => o.bump(2));
attempt("field", () => o.n);
attempt("field write", () => { o.n = 9; return o.n; });
attempt("enum field", () => { o.mode = 2; return "set"; });
attempt("enum field range", () => { o.mode = 7; return "set"; });
attempt("string and enum", () => o.named("p", 1));
attempt("wrong type", () => o.bump("x"));
attempt("range", () => o.bump(2 ** 40));
attempt("missing", () => o.bump());
attempt("fraction", () => o.bump(1.5));
attempt("enum range", () => o.named("p", 9));
attempt("string type", () => o.named(5, 1));
attempt("struct", () => o.move({ x: 4, y: 5 }));
attempt("struct field", () => o.move({ x: "a", y: 5 }));
attempt("struct missing", () => o.move());
attempt("unused field", () => { o.label = "x"; return o.label; });
attempt("unused method", () => o.unused());
attempt("unused method enum", () => o.tint(1));
attempt("unused method enum range", () => o.tint(9));
attempt("accessor read", () => o.twice);
attempt("accessor write", () => { o.twice = 8; return o.n; });
attempt("accessor wrong type", () => { o.twice = "x"; return "set"; });
attempt("missing member", () => o.nothing);
attempt("missing write", () => { o.nothing = 1; return "set"; });
attempt("handle", () => m.read(h));
const g = m.gauge();
attempt("other class", () => m.read(g));
g.ptr.release();
attempt("not a handle", () => m.read({ ptr: { p: 8, t: "Handle<Counter>" } }));
attempt("proxy as handle", () => m.read(o));
attempt("after state", () => o.n);
h.ptr.release();
attempt("method after release", () => o.bump(1));
attempt("field after release", () => o.n);
attempt("write after release", () => { o.n = 1; return "set"; });
attempt("handle after release", () => m.read(h));
attempt("release twice", () => h.ptr.release());

const d = m.derived();
const p = d.ptr.object();
attempt("derived method", () => p.shade(2));
attempt("derived field", () => p.tag);
attempt("derived own field", () => p.extra);
attempt("derived override", () => p.who());
attempt("derived write", () => { p.tag = 3; return p.shade(2); });
attempt("derived wrong type", () => p.shade("x"));
d.ptr.release();
