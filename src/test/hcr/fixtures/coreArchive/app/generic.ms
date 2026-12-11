import { reload } from "std/hcr";
import { bumpFromCore, widthOf } from "../lib/lib";

class Panel {
	size: int32 = 21;
}

reload();
console.log(`HCR-ARCHIVE generic ${widthOf<Panel>(new Panel(), (p: Panel): int32 => p.size)} ${bumpFromCore()}`);
