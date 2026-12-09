export struct Tint { red: float32; green: float32; blue: float32; }

export enum Kind {
	Lift,
	Flash,
	Spawn,
}

export struct Cue = match (kind: Kind) {
	Kind.Lift => { at: float64, seconds: float64, card: string },
	Kind.Flash => { at: float64, seconds: float64, card: string, tint: Tint },
	Kind.Spawn => { at: float64, seconds: float64, card: string, slot: int32 },
};

export function end(this cue: Cue): float64 {
	return cue.at + cue.seconds;
}
