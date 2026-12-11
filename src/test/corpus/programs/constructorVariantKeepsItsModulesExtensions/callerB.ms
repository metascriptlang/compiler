import { Opt, Q, Inl } from "./home";
import { tag } from "./ext";

export function fromB(): string { return `${new Opt("b").t} ${new Q("b").t} ${new Inl("b").t} ${"b".tag()}`; }
