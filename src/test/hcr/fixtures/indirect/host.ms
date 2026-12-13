import { argv, exit } from "std/process";
import { imageOpen, imageSymbol, imageExt } from "std/hcr/image";

@include("./hostCalls.h");

extern function msStringFromCStr(s: cstring): string;

type HcrList = CFunction<() => Ptr<Ptr<void>>>;
type HcrCall = CFunction<() => void>;
type HcrProbe = CFunction<() => int32>;
extern function hcrFixtureCore(name: cstring): Ptr<void>;
extern function hcrFixtureCallName(raw: Ptr<void>, name: cstring): void from "hcrFixtureCallName";
extern function hcrFixtureCallNameInt(raw: Ptr<void>, name: cstring): int32 from "hcrFixtureCallNameInt";
extern function hcrFixtureBindingsMatch(bindings: Ptr<void>, moduleId: cstring, functions: Ptr<void>, variables: Ptr<void>): int32 from "hcrFixtureBindingsMatch";

function listCount(raw: Ptr<void>): int32 {
	const cells = (raw as HcrList)();
	let count: int32 = 0;
	while (cells[count] != null) count += 1;
	return count;
}

function listItem(raw: Ptr<void>, index: int32): string {
	return msStringFromCStr((raw as HcrList)()[index] as cstring);
}

function required(handle: Ptr<void>, name: string): Ptr<void> {
	const raw = imageSymbol(handle, name);
	if (raw == null) {
		console.log("HCR-HOST missing symbol " + name);
		exit(1);
	}
	return raw;
}

function open(path: string): Ptr<void> {
	const image = imageOpen(path);
	if (image == null) {
		console.log("HCR-HOST cannot load " + path);
		exit(1);
	}
	return image;
}

function probe(entry: Ptr<void>, generation: string): void {
	for (const symbol of ["hcrIndirectValue", "hcrShapeValue", "hcrErrorValue", "hcrTickValue"]) {
		const value = (required(entry, symbol) as HcrProbe)();
		console.log("HCR-HOST " + generation + " " + symbol + " -> " + value.toString());
	}
}

function imageName(path: string): string {
	const slash = path.lastIndexOf("/");
	return slash >= 0 ? path.substring(slash + 1, path.length) : path;
}

function imageModuleId(name: string): string {
	const ext = imageExt();
	return name == `module${ext}` ? "app" : name.substring("module.".length, name.length - ext.length);
}

const images: Ptr<void>[] = [];
const names: string[] = [];
const discovered: string[] = [];

function load(path: string): void {
	const name = imageName(path);
	if (discovered.includes(name)) return;
	discovered.push(name);
	const image = open(path);
	const imports = required(image, "HcrImports000");
	const directory = path.substring(0, path.lastIndexOf("/") + 1);
	for (let i: int32 = 0; i < listCount(imports); i += 1) {
		const id = listItem(imports, i);
		load(`${directory}module.${id.replaceAll("/", ".")}${imageExt()}`);
	}
	images.push(image);
	names.push(name);
}

const reloads: string[] = [];
let inReloads = false;
for (let i = 1; i < argv.length; i += 1) {
	if (argv[i] == "--") {
		inReloads = true;
	} else if (inReloads) {
		reloads.push(argv[i]);
	} else {
		load(argv[i]);
	}
}
if (images.length == 0) {
	console.log("usage: host <image in dependency order>... [-- <reload image>...]");
	exit(2);
}
for (const image of images) (required(image, "DatInit000") as HcrCall)();
for (const image of images) (required(image, "Init000") as HcrCall)();
const entry = images[images.length - 1];
probe(entry, "gen1");
const core = hcrFixtureCore(`module.core${imageExt()}` as cstring);
if (core == null) {
	console.log("HCR-HOST the core image is not loaded");
	exit(1);
}

function bindingsMatch(candidate: Ptr<void>, moduleId: string): boolean {
	let matches = true;
	for (let i = 0; i < images.length; i += 1) {
		const found = hcrFixtureBindingsMatch(required(images[i], "HcrBindings000"), moduleId,
			required(candidate, "HcrFunctions000"), required(candidate, "HcrVariables000"));
		if (found < 0) continue;
		console.log("HCR-HOST bindings " + names[i] + " -> " + moduleId + (found == 1 ? " match" : " differ"));
		if (found == 0) matches = false;
	}
	return matches;
}

for (let index = 0; index < reloads.length; index += 1) {
	const path = reloads[index];
	const slot = names.indexOf(imageName(path));
	if (slot < 0) {
		console.log("HCR-HOST no current image for " + path);
		exit(1);
	}
	const moduleId = imageModuleId(imageName(path));
	const candidate = open(path);
	if (!bindingsMatch(candidate, moduleId)) {
		console.log("HCR-HOST rejected " + path);
		console.log("HCR-HOST rejection hcrIndirectValue -> " + (required(entry, "hcrIndirectValue") as HcrProbe)().toString());
		console.log("HCR-HOST rejection hcrTickValue -> " + (required(entry, "hcrTickValue") as HcrProbe)().toString());
		continue;
	}
	(required(core, "msHcrStageBegin") as HcrCall)();
	(required(candidate, "DatInit000") as HcrCall)();
	(required(core, "msHcrStageEnd") as HcrCall)();
	console.log("HCR-HOST staged " + moduleId + " -> " + hcrFixtureCallNameInt(required(core, "msHcrStaged"), moduleId).toString());
	console.log("HCR-HOST staged hcrIndirectValue -> " + (required(entry, "hcrIndirectValue") as HcrProbe)().toString());
	hcrFixtureCallName(required(core, "msHcrCommit"), moduleId);
	(required(candidate, "Init000") as HcrCall)();
	console.log("HCR-HOST reloaded " + path);
	probe(entry, "gen2");
	if (index == 0) {
		hcrFixtureCallName(required(core, "msHcrRollback"), moduleId);
		console.log("HCR-HOST rolled back " + moduleId);
		console.log("HCR-HOST rollback hcrIndirectValue -> " + (required(entry, "hcrIndirectValue") as HcrProbe)().toString());
		console.log("HCR-HOST rollback hcrTickValue -> " + (required(entry, "hcrTickValue") as HcrProbe)().toString());
	} else {
		hcrFixtureCallName(required(core, "msHcrFinalize"), moduleId);
		images[slot] = candidate;
		console.log("HCR-HOST finalized " + moduleId);
	}
}
