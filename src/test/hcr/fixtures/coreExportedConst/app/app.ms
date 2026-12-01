import { exit } from "std/process";
import { reload } from "std/hcr";
import { tableWeight, tableName } from "../lib/table";

reload();
console.log(`HCR-CONST ${tableWeight()} ${tableName()}`);
exit(0);
