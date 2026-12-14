import { globFrom, LazyPath, path, pathFrom } from "std/build";
import { dirname, resolve } from "std/fs/path";

const root = path("../..").resolved();

// A compiler the graph builds stands in the store, where no std or runtime lies beside it, so a command that runs one
// names this tree's for it
export const treeLibDir = root;

// A compiler beside this tree's std and runtime reads them; one elsewhere reads its own. Compared lexically: a symlinked tree reads as outside, which keeps the slower, safe choice.
export function runsAtRoot(running: string, at: string = root): boolean {
	return dirname(resolve(running, root)) == resolve(at, root);
}

export function repoPath(sub: string): LazyPath {
	return pathFrom(root, sub);
}

export function repoGlob(pattern: string): LazyPath[] {
	return globFrom(root, pattern);
}

export const sources = [repoPath("src"), repoPath("std"), repoPath("runtime")];

function ownedDirectory(tier: string): string {
	if (tier.endsWith("/index.ms")) return tier.slice(0, tier.length - "index.ms".length);
	if (tier.startsWith("src/test/") && tier.endsWith(".ms") && !tier.slice("src/test/".length, tier.length).includes("/")) return "";
	throw new Error(`readAtRunTime: '${tier}' is neither a tier index nor a file directly under src/test`);
}

export function readAtRunTime(tiers: string[], tier: string, from: string = root): LazyPath[] {
	const owned = tiers.map(ownedDirectory).filter((dir: string): boolean => dir != "");
	const own = ownedDirectory(tier);
	const inputs: LazyPath[] = ["std", "runtime", "vendor", "docs", "tools", "build.ms", "README.md"].map((sub: string): LazyPath => pathFrom(from, sub));
	const seen: string[] = [];
	function declare(sub: string): void {
		if (seen.includes(sub)) return;
		seen.push(sub);
		inputs.push(pathFrom(from, sub));
	}
	if (own != "") declare(own.slice(0, own.length - 1));
	for (const file of globFrom(from, "src/**")) {
		if (!file.sub.startsWith("src/test/")) {
			declare(file.sub.split("/").slice(0, 2).join("/"));
			continue;
		}
		if (own != "" && file.sub.startsWith(own)) continue;
		if (owned.some((dir: string): boolean => file.sub.startsWith(dir))) {
			if (!file.sub.endsWith(".ms")) declare(file.sub);
		} else if (!tiers.includes(file.sub)) {
			declare(file.sub.split("/").slice(0, 3).join("/"));
		}
	}
	return inputs;
}
