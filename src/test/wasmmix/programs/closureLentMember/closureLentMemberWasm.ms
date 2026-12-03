import { URLSearchParams } from "./closureLentMemberApi";

@wasm
export function joined(init: string): string {
	const q = new URLSearchParams(init);
	let out = "";
	q.forEach((value: string, key: string): void => {
		out += `${key}=${value};`;
	});
	return out;
}
