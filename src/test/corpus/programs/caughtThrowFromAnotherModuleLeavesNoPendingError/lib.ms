export function boom(tag: string): number {
	throw new Error(`boom ${tag}`);
}

export function safe(tag: string): number {
	try {
		return boom(tag);
	} catch {
		return -1;
	}
}

export type Pick = 10 | 20 | 30;

export function pick(n: number): Pick {
	return n as Pick;
}
