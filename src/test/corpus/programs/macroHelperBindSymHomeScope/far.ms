import { Node, bindSym } from "std/meta";

export function farTarget(): int32 { return 9; }

export @comptime function boundFar(): Node | null { return bindSym("farTarget"); }
