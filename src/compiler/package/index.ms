// Package commands that need nothing from the driver: login, logout, whoami, publish, org.
//
// add, remove and install sync command shims through compiler/x, so src/index.ms dispatches them.
// They are imported here so the test runner finds their tests.

import { error } from "../../utils/color";
import { env } from "std/process";
import { ensureDir, removeAll, writeFile } from "std/fs";
import { join } from "std/fs/path";
import { tmpDir } from "../../utils/path";
import { applyArgs, newCliOptions } from "../options";
import { cmdLogin, cmdLogout, cmdWhoami } from "./login";
import { cmdPublish } from "./publish";
import { cmdOrg } from "./org";
import "./add";
import "./remove";
import "./install";
import "./graph";

// Runs one package command; false means it failed and the process exits 1.
export async function runPackageCommand(cmd: string, inputFile: string, extraArgs: string[], dryRun: boolean, projectRoot: string): Promise<boolean> {
	return match (cmd) {
		"login" => {
			return await cmdLogin(projectRoot);
		},
		"logout" => cmdLogout(),
		"whoami" => cmdWhoami(extraArgs),
		"publish" => cmdPublish(projectRoot, dryRun),
		"org" => cmdOrg(inputFile == "" ? extraArgs : [inputFile].concat(extraArgs)),
		_ => {
			console.log(`${error("error")}: ${cmd} is not a package command`);
			return false;
		},
	};
}

test "publish --dry-run takes the dry run wherever the flag stands, and publish without it refuses with no token" {
	const root = join(tmpDir(), `mscPublishDryRun${Date.now()}`);
	const project = join(root, "project");
	const home = join(root, "home");
	const names = ["HOME", "USERPROFILE"];
	const saved = names.map((name: string): string => env.get(name));
	try {
		assert ensureDir(join(project, "src")).ok && ensureDir(home).ok;
		assert writeFile(join(project, "build.ms"), 'export default {\n\tpackage: { name: "probe", version: "1.0.0" },\n};\n').ok;
		assert writeFile(join(project, "src/index.ms"), "export const one = 1;\n").ok;
		for (const name of names) env.set(name, home);
		for (const args of [["publish", "--dry-run"], ["--dry-run", "publish"], ["publish"]]) {
			const opts = newCliOptions();
			assert applyArgs(opts, args, 0).ok, args.join(" ");
			const published = await runPackageCommand(opts.command, opts.inputFile, opts.extraArgs, opts.dryRun, project);
			assert published == (args.length == 2), args.join(" ");
		}
	} finally {
		for (let i: int32 = 0; i < names.length; i += 1) {
			if (saved[i] == "") env.delete(names[i]);
			else env.set(names[i], saved[i]);
		}
		removeAll(root);
	}
}
