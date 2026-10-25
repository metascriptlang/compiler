import { Cell } from "./b1";

export function more(): number { return new Cell<uint8>(1).map((x: uint8): int32 => x + 1).v; }
