// @stdout: 42 false key 1
import { twice, isKey, keyLabel } from "./droppedGlobalTeardownWasm";
import { remember } from "./droppedGlobalTeardownHelper";

console.log(`${twice(21)} ${isKey(null)} ${keyLabel()} ${remember("a", 1)}`);
