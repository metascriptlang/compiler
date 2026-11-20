import { Box } from "./main";

export function tagged(box: Box, s: string): boolean {
	return box.tags.has(s);
}

export function counted(box: Box, s: string): int32 {
	return box.counts.get(s) ?? 0;
}

export function failed(box: Box): string {
	return box.failure.message;
}

export function tagCount(box: Box): number {
	return box.tags.size;
}
