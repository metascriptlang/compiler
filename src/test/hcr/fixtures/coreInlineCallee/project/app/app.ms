import { exit } from "std/process";
import { reload } from "std/hcr";
import { shouted, lengths } from "../lib/words";

interface Method { name: string; arity: number; }

const METHODS: Method[] = [{ name: "ping", arity: 0 }, { name: "tree", arity: 2 }];
const NAMES = METHODS.map((m: Method): string => m.name);
const ARITIES = METHODS.map((m: Method): number => m.arity);

reload();
console.log(`HCR-INLINE-CALLEE ${NAMES.join(",")} ${shouted(NAMES).join(",")}`);
console.log(`HCR-INLINE-CALLEE ${ARITIES.join(",")} ${lengths(NAMES).join(",")}`);
exit(0);
