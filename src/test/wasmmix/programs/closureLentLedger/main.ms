// @columns: mixed
// @ledger-balanced: Cell
// @stdout: 30
import { lent } from "./closureLentLedgerWasm";

console.log(`${lent(4)}`);
