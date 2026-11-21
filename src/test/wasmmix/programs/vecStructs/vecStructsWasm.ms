export enum Tone { Warm = 2, Cool = 5 }
export struct Spot { at: int32; note: string | null; }
export struct Card { id: int32; title: string; tone: Tone; score: float64 | null; ok: boolean; spot: Spot; }

let kept: Vec<Card> = [];

@wasm
export function bumped(cs: Vec<Card>): Vec<Card> {
	const out: Vec<Card> = [];
	for (const c of cs) {
		const s = c.score;
		let nextScore: float64 | null = null;
		if (s == null) { nextScore = 0.5; }
		const n = c.spot.note;
		let nextNote: string | null = null;
		if (n == null) { nextNote = "n"; }
		const tone = c.tone == Tone.Warm ? Tone.Cool : Tone.Warm;
		out.push({ id: c.id + 1, title: c.title + "!", tone: tone, score: nextScore, ok: !c.ok, spot: { at: c.spot.at * 2, note: nextNote } });
	}
	return out;
}

@wasm
export function sumIds(cs: Vec<Card> | null): int32 {
	if (cs == null) { return -1; }
	let total: int32 = 0;
	for (const c of cs) total += c.id;
	return total;
}

@wasm
export function make(n: int32): Vec<Card> | null {
	if (n < 0) { return null; }
	const out: Vec<Card> = [];
	for (let i = 0; i < n; i += 1) {
		let score: float64 | null = null;
		if (i > 0) { score = i * 1.5; }
		let note: string | null = null;
		if (i == 0) { note = "first"; }
		const tone = i % 2 == 0 ? Tone.Warm : Tone.Cool;
		out.push({ id: i, title: `card ${i}`, tone: tone, score: score, ok: i % 2 == 0, spot: { at: i * 10, note: note } });
	}
	return out;
}

@wasm
export function keepCards(sink cs: Vec<Card>): int32 {
	kept = cs;
	return kept.length;
}

@wasm
export function keptTitles(): string {
	let out = "";
	for (let i = 0; i < kept.length; i += 1) {
		if (i > 0) { out += ","; }
		out += kept[i].title;
	}
	return out;
}
