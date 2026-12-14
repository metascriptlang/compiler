const unit: string = ["it", "ems"].join("");

export struct Tally {
	n: int32;
}

export function label(this t: Tally): string {
	return `${t.n} ${unit}`;
}
