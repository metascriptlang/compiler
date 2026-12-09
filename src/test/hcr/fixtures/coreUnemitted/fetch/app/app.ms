import { exit, argv } from "std/process";
import { reload } from "std/hcr";
import { redirects } from "../lib/client";

reload();
if (argv.length > 99) {
	const response = await fetch("http://127.0.0.1:1/");
	if (response.ok) console.log(response.value.text());
}
console.log(`HCR-UNEMITTED fetch ${redirects()}`);
exit(0);
