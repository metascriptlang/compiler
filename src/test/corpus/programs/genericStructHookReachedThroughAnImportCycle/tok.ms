let drops = 0;

export function dropped(): int32 {
	return drops;
}

export struct Tok<T> { v: T; }

function onDestroy<T>(this x: Tok<T>): void {
	drops += 1;
}
