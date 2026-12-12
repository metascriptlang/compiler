export function shouted(words: string[]): string[] { return words.map((w: string): string => w + "!"); }
export function lengths(words: string[]): number[] { return words.map((w: string): number => w.length); }
