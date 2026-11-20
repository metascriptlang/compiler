when (js) {
	export extern class Key {}
	export extern function jsKey(name: string): Key from "({ name: # })";
}
