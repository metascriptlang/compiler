import { reload } from "std/hcr";
import { twice } from "./user";

reload();
console.log(`HCR-TYPE-ONLY module ${twice(21)}`);
