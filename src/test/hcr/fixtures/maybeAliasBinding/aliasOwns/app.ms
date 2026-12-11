import { exit } from "std/process";
import { unsetText } from "./values";
import { reload } from "std/hcr";
import { viaAlias } from "./aAlias";
import { viaInline } from "./bInline";

reload();
console.log(`HCR-MAYBE-ALIAS ${viaAlias("50%")} ${viaInline(7)} ${unsetText()}`);
exit(0);
