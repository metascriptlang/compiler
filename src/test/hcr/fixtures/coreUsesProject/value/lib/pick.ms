import { BODY, Look, TITLE } from "../app/look";
export function pick(n: int32): Look { return n == 0 ? TITLE : BODY; }
