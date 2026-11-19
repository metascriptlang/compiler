// std/os answers from the host on every platform: each function is checked against std/process or an
// invariant of the value, so a platform branch that returns nothing, garbage or another branch's answer shows.
//
// @skip-js: std/os has no JS surface
// @skip-raiser: the raiser tier of std/os has no host queries
// @stdout: platform ok|arch ok|type ok|release ok|hostname ok|cpus ok|memory ok|uptime ok|endianness ok|dirs ok

import { platform as built } from "std/process";
import {
	hostname, platform, arch, machine, type, release, cpuCount, availableParallelism, cpus, totalMem,
	freeMem, uptime, endianness, homeDir, tmpDir, EOL,
} from "std/os";

function verdict(name: string, holds: boolean): string {
	return `${name} ${holds ? "ok" : "BAD"}`;
}

function typeOf(os: string): string {
	return match (os) {
		"windows" => "Windows_NT",
		"darwin" => "Darwin",
		_ => "Linux",
	};
}

function printable(text: string): boolean {
	if (text.byteLength() == 0) return false;
	for (let i = 0; i < text.byteLength(); i++) {
		if (text.byteAt(i) < 32) return false;
	}
	return true;
}

const count = cpuCount();
const usable = availableParallelism();
const listed = cpus();
const total = totalMem();
const free = freeMem();
const up = uptime();
const version = release();

console.log([
	verdict("platform", platform() == built),
	verdict("arch", printable(arch()) && machine() == arch()),
	verdict("type", type() == typeOf(built)),
	verdict("release", printable(version) && version.byteAt(0) >= "0".code && version.byteAt(0) <= "9".code && version.contains(".")),
	verdict("hostname", printable(hostname())),
	verdict("cpus", count >= 1 && usable >= 1 && usable <= count && listed.length == count && printable(listed[0].model) && listed[0].speed >= 0),
	verdict("memory", total > 0 && free > 0 && free <= total),
	verdict("uptime", up > 0.0 && uptime() >= up),
	verdict("endianness", endianness() == "LE"),
	verdict("dirs", printable(homeDir()) && printable(tmpDir()) && EOL == "\n"),
].join("|"));
