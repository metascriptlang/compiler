// @stdout: home home caller
// @stdout: homed home! home home
// @stdout: home caller
// @stdout: home home homed caller
// @stdout: homed home home caller

// A class's constructor signature runs the implementation's body, and the body means what its own
// module wrote: the extension method it calls is the class module's, whichever module calls `new`
// and whichever extensions that module imports.
import { Q, Opt, Inl } from "./home";
import { Kid, kidTag } from "./sub";
import { tag } from "./ext";
import { fromA } from "./callerA";
import { fromB } from "./callerB";

console.log(new Q("s").t, new Q(1).t, "s".tag());
console.log(new Opt(1).t, new Opt("z", "!").t, new Inl("s").t, new Inl(2).t);
console.log(new Kid("k").t, new Q("q").t);
console.log(new Kid("k").t, kidTag());
console.log(fromA());
console.log(fromB());
