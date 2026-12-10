// The DRC ledger and flow counters are std/core/system/drc/ledger.cms and stat.cms, defined only under
// -d:drcLedger / -d:drcStat: runtime/drc.c defines none of them, and a build without the define links none.
// The accessor shims the drop, collect and immortal modules read (drc.h's msDropSlot*, msType*Visit, msThreshold*) are
// those modules' own inline routines: no kept C defines them and no call of them tests the error flag.
// Runtime behaviour: src/test/drcStat/run.ms, the guards that read the ledger, corpus under MSCORPUS_SAN=1.

import { execFileResult, cwd, env } from "std/process";
import { writeFile, ensureDir, removeAll, readFile, readDir } from "std/fs";

const LEDGER = ["msLedgerCount", "msLedgerReport", "msLedgerAlloc", "msLedgerDestroy", "msRcFamilyMismatch", "msPlainRcOnImmortal"];
const STAT = ["msDrcStatAdd", "msDrcStatCycle", "msDrcStatTraced"];

function definesIn(text: string, name: string): boolean {
	for (const line of text.split("\n")) {
		if (line.contains(` ${name}(`) && line.endsWith(") {") && !line.startsWith(" ") && !line.startsWith("\t")) return true;
		if (line.startsWith(`MS_BOOL ${name} =`)) return true;
	}
	return false;
}

function moduleC(suffix: string, flags: string[]): string {
	const root = cwd();
	const mscEnv = env.get("MSC");
	const msc = mscEnv != "" ? mscEnv : `${root}/msc`;
	const at = `${root}/out/drcLedgerIsStd/${flags.length}/${suffix}`;
	removeAll(at);
	ensureDir(at);
	writeFile(`${at}/prog.ms`, "class Node { next: Node | null = null; }\nconst a = new Node();\na.next = a;\nconsole.log(`${a.next != null}`);\n");
	const r = execFileResult(msc, ["build", `${at}/prog.ms`, "--emit=c", "--output=prog", ...flags], at);
	if (r.exitCode != 0) return "error: " + r.errorOutput;
	for (const mode of readDir(`${at}/out`)) {
		for (const file of readDir(`${at}/out/${mode}`)) {
			if (file.endsWith(suffix)) {
				const text = readFile(`${at}/out/${mode}/${file}`);
				return text.ok ? text.value : "error: unreadable " + file;
			}
		}
	}
	return "error: no C unit ending " + suffix;
}

test "drcLedgerIsStd: the std module's C defines the ledger under -d:drcLedger" {
	const c = moduleC("ZsystemZdrcZledgerOcms.c", ["-d:drcLedger"]);
	assert !c.startsWith("error:"), c;
	for (const name of LEDGER) assert definesIn(c, name), `${name} is not defined by std/core/system/drc/ledger.cms`;
	assert definesIn(c, "msImmortalsReleasing"), "msImmortalsReleasing is not defined by std/core/system/drc/ledger.cms";
	assert !c.contains("msMemAllocN0"), "the ledger tables are heap allocated: the pre-port C kept them as static zeroed arrays (bss)";
	assert c.contains("msSizedArray_voidstar__1048576 setKey__"), "the ledger key set is not a module-level fixed array";
}

test "drcLedgerIsStd: the std module's C defines the flow counters under -d:drcStat" {
	const c = moduleC("ZsystemZdrcZstatOcms.c", ["-d:drcStat"]);
	assert !c.startsWith("error:"), c;
	for (const name of STAT) assert definesIn(c, name), `${name} is not defined by std/core/system/drc/stat.cms`;
}

test "drcLedgerIsStd: a build without the defines links no ledger and no counters" {
	const ledger = moduleC("ZsystemZdrcZledgerOcms.c", []);
	const stat = moduleC("ZsystemZdrcZstatOcms.c", []);
	assert !ledger.startsWith("error:"), ledger;
	assert !stat.startsWith("error:"), stat;
	for (const name of LEDGER) assert !definesIn(ledger, name), `${name} is defined without -d:drcLedger`;
	assert !definesIn(ledger, "msImmortalsReleasing"), "msImmortalsReleasing is defined without -d:drcLedger";
	for (const name of STAT) assert !definesIn(stat, name), `${name} is defined without -d:drcStat`;
}

test "drcLedgerIsStd: runtime/drc.c defines none of the ledger and none of the counters" {
	const kept = readFile(`${cwd()}/runtime/drc.c`);
	assert kept.ok;
	const text = kept.ok ? kept.value : "";
	for (const name of LEDGER) assert !definesIn(text, name), `${name} is still defined by runtime/drc.c`;
	for (const name of STAT) assert !definesIn(text, name), `${name} is still defined by runtime/drc.c`;
	assert !text.contains("gLedger") && !text.contains("gDs") && !text.contains("msImmortalsReleasing"), "a ledger or counter global is left in runtime/drc.c";
}

const SHIMS = [
	"msTypeTraceVisit", "msTypeCustodyVisit", "msTypeReachVisit", "msTypeHasFinalize", "msTypeFinalize", "msProcVisit",
	"msThresholdShrunk", "msThresholdGrown", "msDropSlotAt", "msDropSlotSwap", "msDropSlotPtr", "msDropSlotSetPtr", "msDropSlotSetFn",
	"msDropSlotN", "msDropSlotSetN", "msDropResize", "msDropCallSlot",
];

test "drcLedgerIsStd: runtime/drc.h defines none of the accessor shims the std modules replaced" {
	const kept = readFile(`${cwd()}/runtime/drc.h`);
	assert kept.ok;
	const text = kept.ok ? kept.value : "";
	for (const name of SHIMS) assert !text.contains(`${name}(`), `${name} is still defined by runtime/drc.h`;
}

test "drcLedgerIsStd: the drop, collect and immortal modules call no shim and test no error flag after a trace or drop call" {
	for (const suffix of ["ZsystemZdrcZdropOcms.c", "ZsystemZdrcZcollectOcms.c", "ZsystemZdrcZimmortalOcms.c"]) {
		const c = moduleC(suffix, []);
		assert !c.startsWith("error:"), c;
		for (const name of SHIMS) assert !c.contains(`${name}(`), `${suffix} still calls ${name}`;
		assert !c.contains("MS_UNLIKELY(msErr)"), `${suffix} tests the error flag: a visit through a function pointer is NoThrow`;
	}
}
