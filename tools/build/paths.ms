import { globFrom, LazyPath, path, pathFrom } from "std/build";

const root = path("../..").resolved();

export function repoPath(sub: string): LazyPath {
	return pathFrom(root, sub);
}

export function repoGlob(pattern: string): LazyPath[] {
	return globFrom(root, pattern);
}

export const sources = [repoPath("src"), repoPath("std"), repoPath("runtime")];
