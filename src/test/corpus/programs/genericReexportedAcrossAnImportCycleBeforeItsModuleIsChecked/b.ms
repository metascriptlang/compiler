import { apply, applyTyped, applyDeep, guarded } from "./mid";

export function useIt(): string {
	return `${apply<string>(3, (): string => "ok")} ${applyTyped<int32>(2, (): int32 => 7)} ${applyDeep<string>(1, (): string => "deep")} ${guarded((): string => "inferred")}`;
}
