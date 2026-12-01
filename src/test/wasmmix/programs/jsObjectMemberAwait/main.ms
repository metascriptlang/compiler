// @columns: js, mixed
// @stdout: hello hello 200 true
// @stdout: https://a.example/ no
// @stdout: https://b.example/ none
import { body, parsed, chained } from "./jsObjectMemberAwaitWasm";

body("hello").then((line: string): void => {
	console.log(line);
	console.log(`${parsed("https://a.example")} ${parsed("::bad")}`);
	console.log(`${chained("https://b.example")} ${chained("::bad")}`);
});
