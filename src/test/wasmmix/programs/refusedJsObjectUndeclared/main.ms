// @columns: mixed
// @mixed-error: Property 'nothing' does not exist on type 'URL'. Available: href
import { missing } from "./refusedJsObjectUndeclaredWasm";

console.log(missing("https://a.example"));
