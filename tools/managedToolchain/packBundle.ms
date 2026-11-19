import { argv, exit } from "std/process";
import { packBundle, publishedRow } from "./bundleArchive";

const USAGE = "packBundle --bundle BUNDLE_DIR --output RELEASE_DIR [--url-base URL]\n" +
	"BUNDLE_DIR is an assembleBundle output, checked against its manifest first; RELEASE_DIR " +
	"receives msc-toolchain-<host>-<version>-<identity>.tar.xz and its line in SHA256SUMS; " +
	"with URL the row for the compiler's table of published bundles is printed";

function main(): int32 {
	const options = new Map<string, string>();
	for (let i: int32 = 1; i < argv.length; i += 1) {
		const key = argv[i];
		if (key == "--help" || key == "-h") { console.log(USAGE); return 0; }
		if (key != "--bundle" && key != "--output" && key != "--url-base") {
			console.error(USAGE);
			console.error("packBundle: error: unrecognized argument: " + key);
			return 2;
		}
		if (i + 1 >= argv.length) {
			console.error("packBundle: error: " + key + " requires a value");
			return 2;
		}
		i += 1;
		options.set(key, argv[i]);
	}
	for (const key of ["--bundle", "--output"]) {
		if ((options.get(key) ?? "") == "") {
			console.error(USAGE);
			console.error("packBundle: error: " + key + " is required");
			return 2;
		}
	}
	const packed = packBundle(options.get("--bundle") ?? "", options.get("--output") ?? "");
	if (!packed.ok) {
		console.error("packBundle: error: " + packed.error);
		return 1;
	}
	console.log("packed " + packed.value.host + " bundle " + packed.value.identity + " into " +
		packed.value.archive + " bytes=" + String(packed.value.bytes) +
		" sha256=" + packed.value.sha256);
	const urlBase = options.get("--url-base") ?? "";
	if (urlBase != "") { console.log(publishedRow(packed.value, urlBase)); }
	return 0;
}

when (!testBuild) {
	const code = main();
	if (code != 0) { exit(code); }
}
