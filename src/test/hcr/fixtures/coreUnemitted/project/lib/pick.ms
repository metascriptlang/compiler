import { twice } from "../app/look";
export { twice } from "../app/look";

export macro checked(product: Node): Node {
	function refuse(fields: Node | null): void {
		if (fields == null) { return; }
	}
	refuse(product);
	return product;
}

export function label(): string { return "core"; }

test "the re-exported project function doubles" {
	assert twice(2) == 4;
}
