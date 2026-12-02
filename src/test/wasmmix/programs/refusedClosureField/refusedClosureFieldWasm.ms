import { Button } from "./refusedClosureFieldApi";

@wasm
export function wire(): int32 {
	const b = new Button("ok");
	b.onclick = (i: int32): void => {};
	return 1;
}
