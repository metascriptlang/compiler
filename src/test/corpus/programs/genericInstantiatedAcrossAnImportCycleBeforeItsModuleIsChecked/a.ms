import { twice, sixfold, Tag } from "./helper";
import { useIt } from "./b";

export function apply<T>(v: int32, body: () => T): T {
	const n = twice(v);
	return body();
}

export function applyTyped<T>(v: int32, body: () => T): string {
	const tag = new Tag();
	return `${twice(v) / 2}${tag.label}:${body()}`;
}

export function applyDeep<T>(v: int32, body: () => T): string {
	return `${body()} ${sixfold(v)}`;
}

export function guarded<T>(body: () => T): T {
	const before = twice(1);
	try {
		return body();
	} finally {
		sixfold(before);
	}
}

export function run(): string { return useIt(); }
