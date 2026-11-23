import { Vec2, total, bump } from "./b";
export function scaled(p: Vec2): int32 { return total(p.x, p.y) * 2; }
export function readsAfter(p: Vec2): int32 { bump(); return p.x; }
