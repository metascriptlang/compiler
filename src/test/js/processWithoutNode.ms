// std/process starts in a JS bundle whether or not the host is Node.
// Built and run with the compiler under test, $MSC else ./msc.

import { cwd, env, execFileCapture } from "std/process";
import { writeFile, ensureDir } from "std/fs";
import { isAbsolute } from "std/fs/path";

function compilerPath(): string {
	const named = env.get("MSC");
	if (named != "") return isAbsolute(named) ? named : `${cwd()}/${named}`;
	return `${cwd()}/msc`;
}

const reader = `import { argv, arch, execPath, pid, platform } from "std/process";

console.log(\`\${argv.length} \${platform} \${pid} \${execPath.length} \${arch}\`);
`;

function builtReader(): string {
	const dir = `${cwd()}/out/processWithoutNode-${performance.now().toString()}`;
	ensureDir(dir);
	if (!writeFile(`${dir}/main.ms`, reader).ok) throw new Error("cannot write " + dir);
	const r = execFileCapture(compilerPath(), ["build", "--target=js", `--output=${dir}/bundle.js`, "main.ms"], dir);
	if (!r.ok) throw new Error(r.error.output + r.error.errorOutput);
	return `${dir}/bundle.js`;
}

function runNode(args: string[]): string {
	const r = execFileCapture("node", args);
	return r.ok ? r.value.trim() : "FAILED " + r.error.errorOutput;
}

// Loads the bundle as a browser would: with no `process` global.
const withoutProcess = "const u = require('url').pathToFileURL(process.argv[1]).href; delete globalThis.process; import(u);";

test "a bundle with std/process starts without a Node process, with no arguments, executable or pid" {
	assert runNode(["-e", withoutProcess, builtReader()]) == "0 browser 0 0 other";
}

test "the same bundle under Node reads Node's process" {
	const fields = runNode([builtReader()]).split(" ");
	assert fields.length == 5 && fields[0] == "1" && fields[1] != "browser" && fields[2] != "0" && fields[3] != "0" && fields[4] != "other", fields.join(" ");
}
