// A tagged struct, with inline or named arms, built from a literal or by JSON.parse keeps a nullable scalar field of
// its arm: read through the narrowed arm, passed on, written back, cleared and stringified, it holds a zero, a false
// and a value, beside an arm that holds the same field name as a plain scalar.
//
// @stdout: direct 0 0.5 false
// @stdout: {"kind":"Open","host":0,"ratio":0,"flag":false}
// @stdout: {"kind":"Open","host":null,"ratio":null,"flag":null}
// @stdout: {"kind":"Move","host":3,"by":-1}
// @stdout: written 7 2.5 true 2.5 true
// @stdout: cleared null null null
// @stdout: surface {"kind":"Open","host":0,"ratio":0.25,"flag":true}
// @stdout: [{"kind":"Open","host":0,"ratio":null,"flag":false},{"kind":"Move","host":0,"by":0}]
// @stdout: parsed 0 0 false {"kind":"Open","host":0,"ratio":0,"flag":false}
// @stdout: named {"kind":"Open","host":0} 0
// @exit: 0

type HostId = distinct int32;
@delegate function `==`(this a: HostId, b: HostId): boolean;

enum Kind { Move, Open }

struct Command = match (kind: Kind) {
	Kind.Move => { host: HostId, by: int32 },
	Kind.Open => { host: HostId | null, ratio: number | null, flag: boolean | null },
};

function hostText(h: HostId | null): string {
	return h == null ? "null" : `${h as int32}`;
}

function ratioText(r: number | null): string {
	return r == null ? "null" : `${r}`;
}

function flagText(f: boolean | null): string {
	return f == null ? "null" : `${f}`;
}

function direct(c: Command): string {
	if (c.kind == Kind.Open) return `direct ${hostText(c.host)} ${ratioText(c.ratio)} ${flagText(c.flag)}`;
	return "direct move";
}

function written(): string {
	let c: Command = { kind: Kind.Open, host: null, ratio: null, flag: null };
	if (c.kind == Kind.Open) {
		c.host = 7 as HostId;
		c.ratio = 2.5;
		c.flag = true;
		return `written ${hostText(c.host)} ${ratioText(c.ratio)} ${flagText(c.flag)} ${c.ratio} ${c.flag}`;
	}
	return "written move";
}

function cleared(): string {
	let c: Command = { kind: Kind.Open, host: 0 as HostId, ratio: 0, flag: false };
	if (c.kind == Kind.Open) {
		c.host = null;
		c.ratio = null;
		c.flag = null;
		return `cleared ${hostText(c.host)} ${ratioText(c.ratio)} ${flagText(c.flag)}`;
	}
	return "cleared move";
}

struct Opened { kind: Kind; host: HostId | null; }
struct Moved { kind: Kind; by: int32; }
struct Named = match (kind: Kind) {
	Kind.Move => Moved,
	Kind.Open => Opened,
};

function namedHost(n: Named): string {
	if (n.kind == Kind.Open) return hostText(n.host);
	return "move";
}

interface Surface {
	run: (command: Command) => void;
}

console.log(direct({ kind: Kind.Open, host: 0 as HostId, ratio: 0.5, flag: false }));
const zeros: Command = { kind: Kind.Open, host: 0 as HostId, ratio: 0, flag: false };
console.log(JSON.stringify(zeros));
const absent: Command = { kind: Kind.Open, host: null, ratio: null, flag: null };
console.log(JSON.stringify(absent));
const move: Command = { kind: Kind.Move, host: 3 as HostId, by: -1 };
console.log(JSON.stringify(move));
console.log(written());
console.log(cleared());
const surface: Surface = { run: (command: Command): void => { console.log(`surface ${JSON.stringify(command)}`); } };
surface.run({ kind: Kind.Open, host: 0 as HostId, ratio: 0.25, flag: true });
const both: Command[] = [{ kind: Kind.Open, host: 0 as HostId, ratio: null, flag: false }, { kind: Kind.Move, host: 0 as HostId, by: 0 }];
console.log(JSON.stringify(both));
const parsed = JSON.parse<Command>(`{"kind":"Open","host":0,"ratio":0,"flag":false}`);
if (parsed.ok) {
	const c = parsed.value;
	if (c.kind == Kind.Open) console.log(`parsed ${hostText(c.host)} ${ratioText(c.ratio)} ${flagText(c.flag)} ${JSON.stringify(c)}`);
}
const named: Named = { kind: Kind.Open, host: 0 as HostId };
console.log(`named ${JSON.stringify(named)} ${namedHost(named)}`);
