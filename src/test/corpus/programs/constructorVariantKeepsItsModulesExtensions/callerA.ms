import { Q, Opt } from "./home";
import { tag } from "./ext";

export function fromA(): string { return `${new Q("a").t} ${new Q(1).t} ${new Opt(2).t} ${"a".tag()}`; }
