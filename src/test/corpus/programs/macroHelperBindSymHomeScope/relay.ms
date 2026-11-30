import { Node } from "std/meta";
import { boundFar } from "./far";

export @comptime function relayFar(): Node | null { return boundFar(); }
