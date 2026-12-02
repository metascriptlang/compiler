// @columns: mixed
// @ledger-balanced: Tally
// @stdout: alive 1 dead 99
import { churnOwners, dropHeld } from "./jsFunctionKeptReuseManyWasm";
import { jsSurvivors } from "./jsFunctionKeptReuseManyApi";

churnOwners(100);
console.log(jsSurvivors());
dropHeld();
