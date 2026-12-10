import { Cue, Kind, end } from "./cues";

export function spawnEnds(cues: Cue[]): string {
	let out = "";
	for (const c of cues) {
		if (c.kind == Kind.Spawn) out += `${c.slot}:${c.end()}:${end(c)}`;
	}
	return out;
}
