// @columns: js, mixed
// @mixed-error: 'URL' in ~> wasm-placed code uses it, and its 'when' declares it for JS only, where wasm calls only an extern function
// @mixed-error: 'href' is a member of 'URL', a JS object that wasm-placed code holds, and wasm reaches a JS object only by passing it to a JS function: declare an extern function for JS that takes the URL and reads or calls 'href'
// @mixed-error: this is an instanceof test of 'URL', a JS object that wasm-placed code holds ~> declare an extern function for JS that tests it
// @mixed-error: this is a cast to or from 'URL', a JS object that wasm-placed code holds ~> declare an extern function for JS that converts it
// @mixed-error: parameter 'u' is 'ref URL', and a JS object crosses as itself, so the callee cannot put another one in the caller's variable: drop 'ref' and return the object
// @mixed-error: field 'at' of parameter 's' has type 'URL', and a struct crosses the boundary as a copy of its values, which a JS object is not: pass it as a separate parameter
// @stdout: https://a.example/x
// @stdout: true
// @stdout: a.example
// @stdout: a.example a.example
import { hrefOf, tested, cast, hosts } from "./refusedJsObjectWasm";

console.log(hrefOf("https://a.example/x"));
console.log(`${tested("https://a.example/x")}`);
console.log(cast("https://a.example/x"));
console.log(hosts("https://a.example/x"));
