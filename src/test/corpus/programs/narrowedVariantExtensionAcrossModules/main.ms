// @stdout: spawn 3 1.4 1.4
// @stdout: flash 0.5 1.5
// @stdout: re-exported 3:1.4:1.4
// note: an extension called on a variant struct narrowed to one arm, in a module that imports the variant (directly or through a re-export) but not the struct another arm holds (Tint). Before, the arm's symbol was left unresolved, so the member lookup resolved the whole variant declaration again in the importing module, where Tint is not in scope, and the C build stopped with "unresolved type (kind=48) reached codegen".
import { Cue, Kind, end } from "./cue";
import { spawnEnds } from "./spawns";

const cues: Cue[] = [
	{ kind: Kind.Spawn, at: 0.4, seconds: 1.0, card: "a", slot: 3 },
	{ kind: Kind.Flash, at: 1.0, seconds: 0.5, card: "b", tint: { red: 1, green: 0.5, blue: 0 } },
];
for (const c of cues) {
	if (c.kind == Kind.Spawn) console.log(`spawn ${c.slot} ${c.end()} ${end(c)}`);
	if (c.kind == Kind.Flash) console.log(`flash ${c.tint.green} ${c.end()}`);
}
console.log(`re-exported ${spawnEnds(cues)}`);
