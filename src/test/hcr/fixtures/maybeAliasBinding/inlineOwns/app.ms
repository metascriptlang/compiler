import { exit } from "std/process";
import { unsetText } from "./values";
import { reload } from "std/hcr";
import { viaAlias } from "./bAlias";
import { viaInline } from "./aInline";

reload();
console.log(`HCR-MAYBE-ALIAS ${viaAlias("50%")} ${viaInline(7)} ${unsetText()}`);
exit(0);
