// The owner of every shared C name settled from each unit's claim rows alone: a unit lists the names it would define
// (`q name claimant home hook`, whether or not it wins) and the hook names it is the home of (`H name`), and the owner of
// a name is the best claimant by the key below, as the reference settles it from per-module claims. Under the reads oracle the
// build checks the owners the prepare loop elected against these.
import { CEmissionFacts } from "./context";
import { rootedModuleKey } from "./names";
import { lowerOracleOn, recordUnitFacts } from "../../compiler/transam/lowerReads";

class RowClaim {
	claimant: string = "";
	home: boolean = false;
	hook: boolean = false;
}

function padded(n: int32): string {
	let text = `${n}`;
	while (text.length < 10) text = `0${text}`;
	return text;
}

// The keys sort a home before a user, a core module before an image, a hook's home first, ranked modules in rank order before unranked, then by rooted key.
function claimKey(facts: Readonly<CEmissionFacts>, homes: HashMap<string, string>, name: string, claim: RowClaim): string {
	const hookHome = claim.hook && homes.get(name) == claim.claimant;
	const ranks = facts.opRanks;
	const rank = claim.hook && ranks != null && ranks.has(claim.claimant) ? padded(ranks.readonlyGet(claim.claimant)!) : "~";
	return `${claim.home ? "0" : "1"}${facts.hcrCoreUnits.has(claim.claimant) ? "0" : "1"}${hookHome ? "0" : "1"}${rank}\t${rootedModuleKey(facts.moduleNameRoots!, claim.claimant)}`;
}

export function settleClaimRows(facts: Readonly<CEmissionFacts>, paths: string[], units: string[][]): HashMap<string, string> {
	const claims = new HashMap<string, RowClaim[]>();
	const homes = new HashMap<string, string>();
	for (let unit = 0; unit < units.length; unit += 1) {
		for (const row of units[unit]) {
			const f = row.split("\t");
			if (f[0] == "q") {
				const claim = new RowClaim();
				claim.claimant = f[2];
				claim.home = f[3] == "h";
				claim.hook = f[4] == "k";
				const held = claims.get(f[1]);
				if (held == null) claims.set(f[1], [claim]);
				else held.push(claim);
			} else if (f[0] == "H") homes.set(f[1], paths[unit]);
		}
	}
	const settled = new HashMap<string, string>();
	for (const [name, held] of claims) {
		let best: RowClaim | null = null;
		let bestKey = "";
		for (const claim of held) {
			if (claim.hook != held[0].hook) throw new Error(`internal: claim rows settle '${name}' claimed both as a hook and as an instance`);
			const key = claimKey(facts, homes, name, claim);
			if (best != null && key == bestKey && claim.claimant != best.claimant) throw new Error(`internal: claim rows settle '${name}' with two claimants '${best.claimant}' and '${claim.claimant}' of one key`);
			if (best == null || key < bestKey) {
				best = claim;
				bestKey = key;
			}
		}
		settled.set(name, `${best!.claimant}\t${best!.home ? "h" : "n"}`);
	}
	return settled;
}

// The unit rows of every module that prepared, in the order of `paths`; each unit's rows are a function of that unit alone.
export function claimRows(facts: CEmissionFacts, paths: string[], writes: string[][]): string[][] {
	const hookHomeNames = new HashMap<string, string[]>();
	if (facts.hookHomes != null) {
		for (const [name, home] of facts.hookHomes) {
			const held = hookHomeNames.get(home);
			if (held == null) hookHomeNames.set(home, [name]);
			else held.push(name);
		}
	}
	const units: string[][] = [];
	for (let i = 0; i < paths.length; i += 1) {
		const rows: string[] = [];
		for (const write of writes[i]) if (write.startsWith("q\t")) rows.push(write);
		for (const name of hookHomeNames.get(paths[i]) ?? []) rows.push(`H\t${name}`);
		rows.sort();
		units.push(rows);
	}
	return units;
}

export function checkClaimRows(facts: CEmissionFacts, paths: string[], writes: string[][]): void {
	const units = claimRows(facts, paths, writes);
	for (let i = 0; i < paths.length; i += 1) recordUnitFacts("claims", paths[i], units[i]);
	if (!lowerOracleOn()) return;
	const settled = settleClaimRows(facts, paths, units);
	for (const [name, owner] of facts.genericOwners) {
		const expected = `${owner}\t${facts.genericOwnedByHome.has(name) ? "h" : "n"}`;
		const got = settled.get(name);
		if (got == null) throw new Error(`internal: claim rows settle no owner of '${name}', its trees '${expected}'`);
		if (got != expected) throw new Error(`internal: claim rows settle '${name}' to '${got}', its trees to '${expected}'`);
	}
	if (settled.size != facts.genericOwners.size) throw new Error(`internal: claim rows settle ${settled.size} owners, its trees ${facts.genericOwners.size}`);
}
