// @stdout: registry ready
// @stdout: session registers
// @stdout: handler 42 for main
// note: a type-only import evaluates nothing, so it does not order initialization either: `registry` imports only the type `Session` from `session`, whose top level registers a handler into `registry`'s state, and `registry` runs first, as the ES module graph runs once the type import is erased. Before the fix the C, bundled JS and Raiser builds ran `session` first, because the import of its type still ordered the inits, and stopped on `Cannot access 'handler' before initialization`.
import { callHandler } from "./registry";
import { Session, sessionName } from "./session";

const s: Session = { name: sessionName };
console.log(`handler ${callHandler(21)} for ${s.name}`);
