import { exists } from "std/fs";
import { join } from "std/fs/path";
import { loadBuildConfig, DepsSection } from "../buildConfig";
import { SourceKind, isFileDep } from "./version";
import { entryName, LockEntry, Lockfile } from "./lockfile";
import { isGitDep, parseGitSpec, resolveRef, fetchGit } from "./git";
import { gitSrcPath } from "./cache";

export interface PackageWant {
	name: string;
	spec: string;
	dependent: string;
}

export const PROJECT = "the project";

export function wantsOfSection(section: DepsSection, dependent: string): PackageWant[] {
	const wants: PackageWant[] = [];
	for (let i = 0; i < section.keys.length; i++) {
		if (isGitDep(section.values[i])) wants.push({ name: section.keys[i], spec: section.values[i], dependent });
	}
	return wants;
}

export function gitDepsOf(srcPath: string, dependent: string): Result<PackageWant[], string> {
	const buildPath = join(srcPath, "build.ms");
	if (!exists(buildPath)) return Result.ok([]);
	const cfg = loadBuildConfig(buildPath, false);
	if (!cfg.valid) return Result.err(`${dependent}: failed to parse its build.ms`);
	const wants: PackageWant[] = [];
	for (let i = 0; i < cfg.deps.keys.length; i++) {
		const name = cfg.deps.keys[i];
		const spec = cfg.deps.values[i];
		if (isGitDep(spec)) {
			wants.push({ name, spec, dependent });
		} else if (isFileDep(spec)) {
			return Result.err(`${dependent} depends on ${name} from '${spec}': a file: dependency of an installed package cannot be resolved`);
		} else {
			return Result.err(`${dependent} depends on ${name}@${spec}: a registry dependency of a git package is not supported yet, only git: dependencies are installed`);
		}
	}
	return Result.ok(wants);
}

function gitEntryNamed(lock: Lockfile, name: string): LockEntry | null {
	for (const entry of lock.entries) {
		if (entryName(entry.key) == name) return entry;
	}
	return null;
}

function wantMatches(entry: LockEntry, want: PackageWant): boolean {
	const spec = parseGitSpec(want.spec);
	if (!spec.ok) return false;
	return entry.source == SourceKind.Git && spec.value.url == entry.url && (spec.value.ref == entry.gitRef || spec.value.ref == entry.commit);
}

export function wantersOf(lock: Lockfile, root: PackageWant[], name: string): PackageWant[] {
	const found: PackageWant[] = [];
	for (const w of root) if (w.name == name) found.push(w);
	for (const entry of lock.entries) {
		if (entry.source != SourceKind.Git || entry.commit == "") continue;
		const dependent = entryName(entry.key);
		const deps = gitDepsOf(gitSrcPath(entry.url, entry.commit), dependent);
		if (!deps.ok) continue;
		for (const w of deps.value) if (w.name == name) found.push(w);
	}
	return found;
}

function conflictMessage(name: string, entry: LockEntry, wanters: PackageWant[], extra: PackageWant): string {
	const all = wanters.concat([extra]);
	const here: string[] = [];
	const specs: string[] = [];
	const others: string[][] = [];
	for (const w of all) {
		if (wantMatches(entry, w)) {
			if (!here.includes(w.dependent)) here.push(w.dependent);
			continue;
		}
		const at = specs.indexOf(w.spec);
		if (at < 0) {
			specs.push(w.spec);
			others.push([w.dependent]);
		} else if (!others[at].includes(w.dependent)) {
			others[at].push(w.dependent);
		}
	}
	let text = `${name} has two versions in the graph: git:${entry.url}@${entry.commit} wanted by ${here.length == 0 ? "the lock" : here.join(", ")}`;
	for (let i = 0; i < specs.length; i++) text = text + `; ${specs[i]} wanted by ${others[i].join(", ")}`;
	return text + `. A package name resolves to one directory for the whole build, so the graph needs one version of ${name}`;
}

function cycleMessage(path: string[], back: string): string {
	const from = path.indexOf(back);
	return `dependency cycle: ${path.slice(from, path.length).concat([back]).join(" -> ")}`;
}

function stackHas(stack: string[], name: string): boolean {
	return stack.includes(name);
}

export function lockTransitive(lock: Lockfile, root: PackageWant[], name: string, srcPath: string, stack: string[]): Result<void, string> {
	const wants = try gitDepsOf(srcPath, name);
	const path = stack.concat([name]);
	for (const want of wants) {
		if (stackHas(path, want.name)) return Result.err(cycleMessage(path, want.name));
		const spec = try parseGitSpec(want.spec);
		const commit = resolveRef(spec.url, spec.ref);
		if (!commit.ok) return Result.err(`cannot lock ${want.name} for ${name}: ${commit.error}`);
		const known = gitEntryNamed(lock, want.name);
		if (known != null) {
			if (known.source == SourceKind.Git && known.url == spec.url && known.commit == commit.value) continue;
			const wanters = wantersOf(lock, root, want.name).filter((w: PackageWant): boolean => wantMatches(known, w));
			if (wanters.length > 0) return Result.err(conflictMessage(want.name, known, wanters, want));
		}
		const fetched = fetchGit(spec.url, commit.value, known != null && known.commit == commit.value ? known.integrity : "");
		if (!fetched.ok) return Result.err(`cannot lock ${want.name} for ${name}: ${fetched.error}`);
		const entry: LockEntry = {
			key: want.name + "@" + want.spec,
			source: SourceKind.Git,
			version: "",
			integrity: fetched.value.hash,
			url: spec.url,
			gitRef: spec.ref,
			commit: commit.value,
			depKeys: [],
			depValues: [],
		};
		let replaced = false;
		for (let i = 0; i < lock.entries.length; i++) {
			if (entryName(lock.entries[i].key) == want.name) {
				lock.entries[i] = entry;
				replaced = true;
			}
		}
		if (!replaced) lock.entries.push(entry);
		const below = lockTransitive(lock, root, want.name, gitSrcPath(spec.url, commit.value), path);
		if (!below.ok) return below;
	}
	return Result.ok(null);
}

function graphCycle(names: string[], edges: string[][]): string {
	const state: number[] = names.map((n: string): number => 0);
	const visit = (at: number, path: string[]): string => {
		state[at] = 1;
		const here = path.concat([names[at]]);
		for (const to of edges[at]) {
			const next = names.indexOf(to);
			if (next < 0) continue;
			if (state[next] == 1) return cycleMessage(here, to);
			if (state[next] == 0) {
				const found = visit(next, here);
				if (found != "") return found;
			}
		}
		state[at] = 2;
		return "";
	};
	for (let i = 0; i < names.length; i++) {
		if (state[i] != 0) continue;
		const found = visit(i, []);
		if (found != "") return found;
	}
	return "";
}

export function checkGraph(lock: Lockfile, root: PackageWant[]): string[] {
	const problems: string[] = [];
	const names: string[] = [];
	const edges: string[][] = [];
	for (const entry of lock.entries) {
		if (entry.source != SourceKind.Git || entry.commit == "") continue;
		const dependent = entryName(entry.key);
		const deps = gitDepsOf(gitSrcPath(entry.url, entry.commit), dependent);
		if (!deps.ok) {
			problems.push(deps.error);
			continue;
		}
		names.push(dependent);
		edges.push(deps.value.map((w: PackageWant): string => w.name));
		for (const want of deps.value) {
			const known = gitEntryNamed(lock, want.name);
			if (known == null) {
				problems.push(`${dependent} needs ${want.name}@${want.spec}; msc.lock has no entry for it, run \`msc add\` for ${dependent} again`);
				continue;
			}
			if (wantMatches(known, want)) continue;
			const spec = parseGitSpec(want.spec);
			const resolved = spec.ok && spec.value.url == known.url ? resolveRef(spec.value.url, spec.value.ref) : null;
			if (resolved != null && resolved.ok && resolved.value == known.commit) continue;
			problems.push(conflictMessage(want.name, known, wantersOf(lock, root, want.name).filter((w: PackageWant): boolean => wantMatches(known, w)), want));
		}
	}
	const cycle = graphCycle(names, edges);
	if (cycle != "") problems.push(cycle);
	return problems;
}

test "a cycle among package names is named from where it closes" {
	assert graphCycle(["x", "y"], [["y"], ["x"]]) == "dependency cycle: x -> y -> x";
	assert graphCycle(["x", "y", "z"], [["y", "z"], ["z"], []]) == "";
}
