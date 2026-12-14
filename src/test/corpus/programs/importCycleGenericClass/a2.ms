import { Box } from "./a1";

export function grow(): number { return new Box<uint8>(1).map((x: uint8): int32 => x + 1).v; }
