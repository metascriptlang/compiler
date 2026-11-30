// @stdout: #00FF00 r
// @stdout: 2 a 2
// @stdout: x4 K
// @stdout: x4 K
// @stdout: 256
// @stdout: a a 6 4
// @stdout: circle 1
// @stdout: h 2 dev
// @stdout: prod 3
// @stdout: 4 3
// @stdout: prod 7
// @stdout: dev:80 dev
// @stdout: / 6
// @stdout: /
// @stdout: 3 x
// @stdout: off b
// @stdout: 6 5 7 x
// note: a fresh `{…} satisfies Config` into a writable `Config` slot (declaration, argument, return) takes a written `mode`; the targets `satisfies` meets most often, each accepted by tsc 5.9.2 and printing node's line: a Record over literal keys and over `string` (the literal keeps its own keys), an array of objects, arrow parameters typed from an object type and from a mapped type, a tuple, a literal and a function, an arrow's returned literal, a nested satisfies, an operand that is a call or a name, `satisfies never` after an if chain that leaves nothing, and, wider than TypeScript, a class target and an array literal that keep `Sw` and `Kind[]`, so the value reaches a writable `Sw` and a `Kind[]` slot.
type Colors = "red" | "green" | "blue";
const palette = { red: "r", green: "#00ff00", blue: "b" } satisfies Record<Colors, string>;
console.log(palette.green.toUpperCase(), palette.red);

type Kind = "a" | "b";
interface Row { kind: Kind; n: number }
const rows = [{ kind: "a", n: 1 }, { kind: "b", n: 2 }] satisfies Row[];
const first: Kind = rows[0].kind;
console.log(rows.length, first, rows[1].n);

type Handlers = { click: (e: { x: number }) => string; key: (e: { code: string }) => string };
const handlers = { click: (e) => "x" + (e.x + 1), key: (e) => e.code } satisfies Handlers;
console.log(handlers.click({ x: 3 }), handlers.key({ code: "K" }));

interface Events { click: { x: number }; key: { code: string } }
const mapped = { click: (e) => "x" + (e.x + 1), key: (e) => e.code } satisfies { [K in keyof Events]: (e: Events[K]) => string };
console.log(mapped.click({ x: 3 }), mapped.key({ code: "K" }));

const rgb = [255, 0, 1] satisfies [number, number, number];
console.log(rgb[0] + rgb[2]);

const s = "a" satisfies "a" | "b";
const t: "a" = s;
const five = 5 satisfies number;
const double = ((x: number) => x * 2) satisfies (x: number) => number;
console.log(s, t, five + 1, double(2));

interface Shape { kind: "circle" | "square"; size: number }
const mk = () => ({ kind: "circle", size: 1 } satisfies Shape);
const made = mk();
const madeKind: "circle" = made.kind;
console.log(madeKind, made.size);

interface Db { host: string; port: number }
const cfg = { db: { host: "h", port: 1 } satisfies Db, mode: "dev" };
console.log(cfg.db.host, cfg.db.port + 1, cfg.mode);

type Mode = "dev" | "prod";
interface Config { mode: Mode; port: number }
function load(): Config { return { mode: "prod", port: 1 }; }
const loaded = load() satisfies Config;
const three = 3;
three satisfies number;
console.log(loaded.mode, three);

type Figure = { kind: "circle"; r: number } | { kind: "square"; s: number };
function area(f: Figure): number {
	if (f.kind == "circle") return 3 * f.r * f.r;
	else if (f.kind == "square") return f.s * f.s;
	else return f satisfies never;
}
console.log(area({ kind: "square", s: 2 }), area({ kind: "circle", r: 1 }));

function start(c: Config): string { return c.mode + ":" + c.port; }
function fresh(): Config { return { mode: "dev", port: 7 } satisfies Config; }
const slot: Config = { mode: "dev", port: 7 } satisfies Config;
slot.mode = "prod";
console.log(slot.mode, fresh().port);
console.log(start({ mode: "dev", port: 80 } satisfies Config), fresh().mode);

const routes = { home: "/", about: "/about" } satisfies Record<string, string>;
console.log(routes.home, routes.about.length);
const frozen = { home: "/", about: "/about" } as const satisfies Record<string, string>;
const homePath: "/" = frozen.home;
console.log(homePath);
const ops = { inc: (e) => e.x + 1 } satisfies Record<string, (e: { x: number }) => number>;
const pick = { a: "x" } satisfies Record<string, "x" | "y">;
const picked: "x" = pick.a;
console.log(ops.inc({ x: 2 }), picked);

class Sw { mode: "on" | "off" = "off"; }
function flip(s: Sw): void { s.mode = "off"; }
const sw = { mode: "on" } satisfies Sw;
flip(sw);
const ks = ["a", "b"] satisfies Kind[];
const ws: Kind[] = ks;
ws[0] = "b";
console.log(sw.mode, ks[0]);

const table = { a: 1, b: 2, c: 3 } satisfies Record<"a" | "b" | "c", number>;
interface Opt { id: number; label?: string }
class Stamped { n: number = 7; m: number; }
const opt = { id: 5 } satisfies Opt;
const stamped = { m: 1 } satisfies Stamped;
console.log(table.a + table.b + table.c, opt.id, stamped.n, opt.label ?? "x");
