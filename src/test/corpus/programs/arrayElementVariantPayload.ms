// A variant payload read or written through a guarded array element keeps the declared type of the
// variant the guard pinned, when other variants of the element lack the field or type it otherwise.
// Axes: a nested tagged struct, a nullable one, a scalar union and a string-tagged union as the
// payload; a constant, a parameter and a loop index; one pinned variant and several.
//
// @stdout: nested=5 cond=g7 several=5,5 absent=0
// @stdout: nullable=5 null=-1 scalar=9
// @stdout: text=ab! count=n8 other=-
// @stdout: literal=lit! other=w3
// @stdout: written=42 replaced=3 text=xy
// @stdout: sum=15
// @exit: 0

enum LifeKind { Always, Turns, While }

type Life = match (kind: LifeKind) {
	LifeKind.Always => { flag: boolean },
	LifeKind.Turns => { applied: int32, left: int32 },
	LifeKind.While => { gate: Gate },
};

enum GateKind { Named, Level }

type Gate = match (kind: GateKind) {
	GateKind.Named => { name: string },
	GateKind.Level => { level: int32 },
};

enum SkillKind { Buff, Ward, Draw, Maybe, Plain, Mixed }

type Skill = match (kind: SkillKind) {
	SkillKind.Buff => { amount: int16, life: Life },
	SkillKind.Ward => { amount: int16, life: Life },
	SkillKind.Draw => { count: int16 },
	SkillKind.Maybe => { life: Life | null },
	SkillKind.Plain => { life: int32 },
	SkillKind.Mixed => { held: int32 | string },
};

type Tagged = { t: "held", v: int32 | string } | { t: "plain", w: int32 };

function skills(): Skill[] {
	return [
		{ kind: SkillKind.Buff, amount: 3, life: { kind: LifeKind.Turns, applied: 1, left: 5 } },
		{ kind: SkillKind.Ward, amount: 2, life: { kind: LifeKind.Turns, applied: 1, left: 5 } },
		{ kind: SkillKind.Draw, count: 1 },
		{ kind: SkillKind.Maybe, life: { kind: LifeKind.Turns, applied: 0, left: 5 } },
		{ kind: SkillKind.Maybe, life: null },
		{ kind: SkillKind.Plain, life: 9 },
		{ kind: SkillKind.Mixed, held: "ab" },
		{ kind: SkillKind.Mixed, held: 7 },
		{ kind: SkillKind.Buff, amount: 1, life: { kind: LifeKind.While, gate: { kind: GateKind.Named, name: "g7" } } },
	];
}

function turnsLeft(all: readonly Skill[], i: int32): int32 {
	return match (all[i].kind) {
		SkillKind.Buff => match (all[i].life.kind) {
			LifeKind.Turns => all[i].life.left,
			_ => 0,
		},
		_ => 0,
	};
}

function gateName(all: readonly Skill[], i: int32): string {
	if (all[i].kind == SkillKind.Buff && all[i].life.kind == LifeKind.While && all[i].life.gate.kind == GateKind.Named) return all[i].life.gate.name;
	return "?";
}

function leftOfEither(all: Skill[], i: int32): int32 {
	if (all[i].kind == SkillKind.Buff || all[i].kind == SkillKind.Ward) {
		if (all[i].life.kind == LifeKind.Turns) return all[i].life.left;
	}
	return 0;
}

function maybeLeft(all: Skill[], i: int32): int32 {
	if (all[i].kind == SkillKind.Maybe) {
		if (all[i].life != null && all[i].life.kind == LifeKind.Turns) return all[i].life.left;
		return -1;
	}
	if (all[i].kind == SkillKind.Plain) return all[i].life;
	return 0;
}

function heldText(all: Skill[], i: int32): string {
	if (all[i].kind != SkillKind.Mixed) return "-";
	if (typeof all[i].held == "string") return all[i].held + "!";
	if (typeof all[i].held == "number") return `n${all[i].held + 1}`;
	return "?";
}

function taggedText(all: Tagged[], i: int32): string {
	if (all[i].t == "held" && typeof all[i].v == "string") return all[i].v + "!";
	if (all[i].t == "plain") return `w${all[i].w}`;
	return "?";
}

function main(): void {
	const all = skills();
	console.log(`nested=${turnsLeft(all, 0)} cond=${gateName(all, 8)} several=${leftOfEither(all, 0)},${leftOfEither(all, 1)} absent=${leftOfEither(all, 2)}`);
	console.log(`nullable=${maybeLeft(all, 3)} null=${maybeLeft(all, 4)} scalar=${maybeLeft(all, 5)}`);
	console.log(`text=${heldText(all, 6)} count=${heldText(all, 7)} other=${heldText(all, 0)}`);
	const tagged: Tagged[] = [{ t: "held", v: "lit" }, { t: "plain", w: 3 }];
	console.log(`literal=${taggedText(tagged, 0)} other=${taggedText(tagged, 1)}`);

	let written = 0;
	if (all[0].kind == SkillKind.Buff && all[0].life.kind == LifeKind.Turns) {
		all[0].life.left = 40;
		all[0].life.left += 2;
		written = all[0].life.left;
	}
	let replaced = 0;
	if (all[1].kind == SkillKind.Ward) {
		all[1].life = { kind: LifeKind.Turns, applied: 2, left: 3 };
		if (all[1].life.kind == LifeKind.Turns) replaced = all[1].life.left;
	}
	let text = "";
	if (all[6].kind == SkillKind.Mixed) {
		all[6].held = "x" + "y";
		if (typeof all[6].held == "string") text = all[6].held;
	}
	console.log(`written=${written} replaced=${replaced} text=${text}`);

	const fresh = skills();
	let sum = 0;
	for (let i = 0; i < fresh.length; i++) {
		if (fresh[i].kind == SkillKind.Buff || fresh[i].kind == SkillKind.Ward) {
			if (fresh[i].life.kind == LifeKind.Turns) sum += fresh[i].life.left;
		} else if (fresh[i].kind == SkillKind.Maybe) {
			if (fresh[i].life != null && fresh[i].life.kind == LifeKind.Turns) sum += fresh[i].life.left;
		}
	}
	console.log(`sum=${sum}`);
}
main();
