import type { Session } from "./session";

let handler: ((n: int32) => int32) | null = null;
console.log("registry ready");

export function register(f: (n: int32) => int32): void {
	handler = f;
}

export function callHandler(n: int32): int32 {
	return handler!(n);
}

export function describe(s: Session): string {
	return s.name;
}
