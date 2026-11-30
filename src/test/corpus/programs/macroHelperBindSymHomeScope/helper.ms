import { Node, bindSym } from "std/meta";

export function target(): int32 { return 7; }

export @comptime function boundTarget(): Node | null { return bindSym("target"); }

export @comptime function boundGeneric<T>(seed: T): Node | null { return bindSym("target"); }
