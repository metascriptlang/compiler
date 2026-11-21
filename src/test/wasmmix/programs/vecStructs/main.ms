// @stdout: 2/first é!/Cool/0.5/false/6:n | 8/!/Warm/~/true/-8:~
// @stdout: 8 -1 0
// @stdout: 0/card 0/Warm/~/true/0:first | 1/card 1/Cool/1.5/false/10:~
// @stdout: ~ 0
// @stdout: 2 first é,
import { Tone, Card, bumped, sumIds, make, keepCards, keptTitles } from "./vecStructsWasm";

function showText(v: string | null): string {
	if (v == null) { return "~"; }
	return v;
}

function showNum(v: float64 | null): string {
	if (v == null) { return "~"; }
	return `${v}`;
}

function show(c: Card): string {
	return `${c.id}/${c.title}/${c.tone}/${showNum(c.score)}/${c.ok}/${c.spot.at}:${showText(c.spot.note)}`;
}

function showAll(cs: Vec<Card>): string {
	const parts: Vec<string> = [];
	for (const c of cs) parts.push(show(c));
	return parts.join(" | ");
}

const cs: Vec<Card> = [
	{ id: 1, title: "first é", tone: Tone.Warm, score: null, ok: true, spot: { at: 3, note: null } },
	{ id: 7, title: "", tone: Tone.Cool, score: 2.5, ok: false, spot: { at: -4, note: "ünï" } },
];
console.log(showAll(bumped(cs)));
const none: Vec<Card> = [];
console.log(`${sumIds(cs)} ${sumIds(null)} ${sumIds(none)}`);
const made = make(2);
console.log(made == null ? "~" : showAll(made));
const missing = make(-1);
const empty = make(0);
console.log(`${missing == null ? "~" : showAll(missing)} ${empty == null ? "~" : `${empty.length}`}`);
const more: Vec<Card> = [
	{ id: 1, title: "first é", tone: Tone.Warm, score: null, ok: true, spot: { at: 3, note: null } },
	{ id: 7, title: "", tone: Tone.Cool, score: 2.5, ok: false, spot: { at: -4, note: "ünï" } },
];
const n = keepCards(move more);
console.log(`${n} ${keptTitles()}`);
