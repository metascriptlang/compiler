export interface TierSubject {
	file: string;
	candidate: boolean;
}

// true: the tier spawns a compiler (MSC, execPath or builtModuleC) or is itself the subject (lang); false: compiled by the compiler running the build
export const TIER_SUBJECTS: TierSubject[] = [
	{ file: "src/test/c/index.ms", candidate: true },
	{ file: "src/test/c/core.ms", candidate: true },
	{ file: "src/test/cSlow/index.ms", candidate: true },
	{ file: "src/test/js/index.ms", candidate: true },
	{ file: "src/test/js/core.ms", candidate: true },
	{ file: "src/test/handoff/index.ms", candidate: false },
	{ file: "src/test/handoff/core.ms", candidate: false },
	{ file: "src/test/handoffSlow/index.ms", candidate: false },
	{ file: "src/test/checker3pass/index.ms", candidate: false },
	{ file: "src/test/lang/index.ms", candidate: true },
	{ file: "src/test/lang/core.ms", candidate: true },
	{ file: "src/test/fmt/index.ms", candidate: false },
	{ file: "src/test/helpers.ms", candidate: false },
	{ file: "src/test/crypto/index.ms", candidate: false },
];

export const SPAWNS_A_COMPILER = 'builtModuleC\\(|env\\.get\\("MSC"\\)|execPath';

export function needsCandidate(tiers: string[], subjects: TierSubject[], file: string): boolean {
	for (const tier of tiers) {
		if (!subjects.some((s: TierSubject): boolean => s.file == tier)) throw new Error(`tier '${tier}' is not classified in TIER_SUBJECTS`);
	}
	for (const s of subjects) {
		if (!tiers.includes(s.file)) throw new Error(`TIER_SUBJECTS names '${s.file}', which is not a tier`);
	}
	return subjects.find((s: TierSubject): boolean => s.file == file)!.candidate;
}
