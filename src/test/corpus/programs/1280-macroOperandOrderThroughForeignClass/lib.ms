import { Node } from "std/meta";

class Ty { kind: int32 = 0; }
class Field { type: Ty = new Ty(); }

function pair(type: Ty, operands: Ty[]): Ty { return type; }

export macro stage(form: Node): Node {
	function at(fields: Field[], i: number): Ty { return pair(fields[i].type, []); }
	return form;
}

export macro stageArrow(form: Node): Node {
	const at = (fields: Field[], i: number): Ty => pair(fields[i].type, []);
	return form;
}
