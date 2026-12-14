import * as os from "std/fs";
import { cwd as osCwd, env as osEnv, execPath as osExecPath } from "std/process";
import { IoError } from "std/io/errors";
import { Buffer } from "std/core/buffer";

export interface System {
	readFile: (path: string) => Result<string, IoError>;
	readFileBytes: (path: string) => Result<Buffer, IoError>;
	writeFile: (path: string, content: string) => Result<void, IoError>;
	appendFile: (path: string, content: string) => Result<void, IoError>;
	exists: (path: string) => boolean;
	isFile: (path: string) => boolean;
	isDir: (path: string) => boolean;
	isExecutable: (path: string) => boolean;
	readDir: (path: string) => string[];
	realpath: (path: string) => string;
	ensureDir: (path: string) => Result<void, IoError>;
	mkdir: (path: string) => Result<void, IoError>;
	remove: (path: string) => Result<void, IoError>;
	removeAll: (path: string) => Result<void, IoError>;
	rmdir: (path: string) => Result<void, IoError>;
	rename: (oldPath: string, newPath: string) => Result<void, IoError>;
	symlink: (target: string, path: string) => Result<void, IoError>;
	copyFile: (src: string, dst: string) => Result<void, IoError>;
	fileSize: (path: string) => number;
	modifiedTime: (path: string) => number;
	changedTime: (path: string) => number;
	changeStamp: (path: string) => string;
	getEnv: (name: string) => string;
	cwd: () => string;
	execPath: () => string;
}

export function machineSystem(): System {
	return {
		readFile: (path: string): Result<string, IoError> => os.readFile(path),
		readFileBytes: (path: string): Result<Buffer, IoError> => os.readFileBytes(path),
		writeFile: (path: string, content: string): Result<void, IoError> => os.writeFile(path, content),
		appendFile: (path: string, content: string): Result<void, IoError> => os.appendFile(path, content),
		exists: (path: string): boolean => os.exists(path),
		isFile: (path: string): boolean => os.isFile(path),
		isDir: (path: string): boolean => os.isDir(path),
		isExecutable: (path: string): boolean => os.isExecutable(path),
		readDir: (path: string): string[] => os.readDir(path),
		realpath: (path: string): string => os.realpath(path),
		ensureDir: (path: string): Result<void, IoError> => os.ensureDir(path),
		mkdir: (path: string): Result<void, IoError> => os.mkdir(path),
		remove: (path: string): Result<void, IoError> => os.remove(path),
		removeAll: (path: string): Result<void, IoError> => os.removeAll(path),
		rmdir: (path: string): Result<void, IoError> => os.rmdir(path),
		rename: (oldPath: string, newPath: string): Result<void, IoError> => os.rename(oldPath, newPath),
		symlink: (target: string, path: string): Result<void, IoError> => os.symlink(target, path),
		copyFile: (src: string, dst: string): Result<void, IoError> => os.copyFile(src, dst),
		fileSize: (path: string): number => os.fileSize(path),
		modifiedTime: (path: string): number => os.modifiedTime(path),
		changedTime: (path: string): number => os.changedTime(path),
		changeStamp: (path: string): string => os.changeStamp(path),
		getEnv: (name: string): string => osEnv.get(name),
		cwd: (): string => osCwd(),
		execPath: (): string => osExecPath,
	};
}

export function readFile(system: Readonly<System> | null, path: string): Result<string, IoError> {
	return system != null ? system.readFile(path) : os.readFile(path);
}

export function readFileBytes(system: Readonly<System> | null, path: string): Result<Buffer, IoError> {
	return system != null ? system.readFileBytes(path) : os.readFileBytes(path);
}

export function writeFile(system: Readonly<System> | null, path: string, content: string): Result<void, IoError> {
	return system != null ? system.writeFile(path, content) : os.writeFile(path, content);
}

export function appendFile(system: Readonly<System> | null, path: string, content: string): Result<void, IoError> {
	return system != null ? system.appendFile(path, content) : os.appendFile(path, content);
}

export function exists(system: Readonly<System> | null, path: string): boolean {
	return system != null ? system.exists(path) : os.exists(path);
}

export function isFile(system: Readonly<System> | null, path: string): boolean {
	return system != null ? system.isFile(path) : os.isFile(path);
}

export function isDir(system: Readonly<System> | null, path: string): boolean {
	return system != null ? system.isDir(path) : os.isDir(path);
}

export function isExecutable(system: Readonly<System> | null, path: string): boolean {
	return system != null ? system.isExecutable(path) : os.isExecutable(path);
}

export function readDir(system: Readonly<System> | null, path: string): string[] {
	return system != null ? system.readDir(path) : os.readDir(path);
}

export function realpath(system: Readonly<System> | null, path: string): string {
	return system != null ? system.realpath(path) : os.realpath(path);
}

export function ensureDir(system: Readonly<System> | null, path: string): Result<void, IoError> {
	return system != null ? system.ensureDir(path) : os.ensureDir(path);
}

export function mkdir(system: Readonly<System> | null, path: string): Result<void, IoError> {
	return system != null ? system.mkdir(path) : os.mkdir(path);
}

export function remove(system: Readonly<System> | null, path: string): Result<void, IoError> {
	return system != null ? system.remove(path) : os.remove(path);
}

export function removeAll(system: Readonly<System> | null, path: string): Result<void, IoError> {
	return system != null ? system.removeAll(path) : os.removeAll(path);
}

export function rmdir(system: Readonly<System> | null, path: string): Result<void, IoError> {
	return system != null ? system.rmdir(path) : os.rmdir(path);
}

export function rename(system: Readonly<System> | null, oldPath: string, newPath: string): Result<void, IoError> {
	return system != null ? system.rename(oldPath, newPath) : os.rename(oldPath, newPath);
}

export function symlink(system: Readonly<System> | null, target: string, path: string): Result<void, IoError> {
	return system != null ? system.symlink(target, path) : os.symlink(target, path);
}

export function copyFile(system: Readonly<System> | null, src: string, dst: string): Result<void, IoError> {
	return system != null ? system.copyFile(src, dst) : os.copyFile(src, dst);
}

export function fileSize(system: Readonly<System> | null, path: string): number {
	return system != null ? system.fileSize(path) : os.fileSize(path);
}

export function modifiedTime(system: Readonly<System> | null, path: string): number {
	return system != null ? system.modifiedTime(path) : os.modifiedTime(path);
}

export function changedTime(system: Readonly<System> | null, path: string): number {
	return system != null ? system.changedTime(path) : os.changedTime(path);
}

export function changeStamp(system: Readonly<System> | null, path: string): string {
	return system != null ? system.changeStamp(path) : os.changeStamp(path);
}

export function cwd(system: Readonly<System> | null): string {
	return system != null ? system.cwd() : osCwd();
}

export function execPath(system: Readonly<System> | null): string {
	return system != null ? system.execPath() : osExecPath;
}

export function getEnv(system: Readonly<System> | null, name: string): string {
	return system != null ? system.getEnv(name) : osEnv.get(name);
}

export function exitCodeBits(code: int64): int32 {
	const sameDwordBits = code > 2147483647 ? code - 4294967296 : code;
	return sameDwordBits as int32;
}

test "exitCodeBits keeps a DWORD's 32 bits and a POSIX code as it is" {
	assert exitCodeBits(0) == 0 && exitCodeBits(255) == 255 && exitCodeBits(-1) == -1;
	assert exitCodeBits(3221226505) == -1073740791 && exitCodeBits(4294967295) == -1;
}
