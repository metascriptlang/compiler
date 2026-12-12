import { make } from "./mid";

export function useIt(): string {
	return make().map<string>((x: int32): string => `${x}`);
}
