export function* words(): Iterator<string> { yield "a"; yield "bc"; }

export function firstWord(): IteratorResult<string> {
	return words().next();
}
