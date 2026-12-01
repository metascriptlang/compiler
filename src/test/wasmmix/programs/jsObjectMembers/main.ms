// @columns: js, mixed
// @stdout: a.example /x/y
// @stdout: https://a.example/moved?a=1
// @stdout: 1 none true 2 a=1&added=yes https://a.example/x?a=1&added=yes
// @stdout: true false
// @stdout: a=1&b=2&by=wasm
// @stdout: 3 true
import { URLSearchParams } from "./jsObjectMembersApi";
import { parts, moved, params, valid, made, sizeOf, same } from "./jsObjectMembersWasm";

console.log(parts("https://a.example/x/y?q=1"));
console.log(moved("https://a.example/x?a=1"));
console.log(params("https://a.example/x?a=1"));
console.log(`${valid("https://ok.example")} ${valid("not a url")}`);
console.log(made("a=1&b=2").toString());
console.log(`${sizeOf(new URLSearchParams("p=1&q=2&r=3"))} ${same("https://a.example/?k=v")}`);
