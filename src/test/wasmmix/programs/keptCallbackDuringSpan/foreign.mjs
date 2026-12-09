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

const ns = [1, 2];
m.listen((n) => {
	ns[1] = 50;
});
attempt("kept", () => m.bump({ base: ns, off: 0, len: 2 }));
console.log(ns.join(","));
m.forget();
attempt("forgotten", () => m.bump({ base: ns, off: 0, len: 2 }));
console.log(ns.join(","));
