import { MINIMUM_MACOS_VERSION } from "./darwinConfig";

export const DARWIN_HEADERS = "lib/libc/include/any-darwin-any";
export const DARWIN_LIBSYSTEM = "lib/libc/darwin/libSystem.tbd";
export const DARWIN_BUILTINS_NAME = "libclang_rt.osx.a";
export const DARWIN_UBSAN_MINIMAL_NAME = "libclang_rt.ubsan_minimal_osx.a";
export const DARWIN_UBSAN_MINIMAL_TARGET = "clang_rt.ubsan_minimal_osx";

export struct DarwinSlice {
	arch: string;
	cpuType: uint32;
	cpuSubtype: uint32;
}

export const DARWIN_SLICES: DarwinSlice[] = [
	{ arch: "x86_64", cpuType: 0x01000007, cpuSubtype: 3 },
	{ arch: "arm64", cpuType: 0x0100000c, cpuSubtype: 0 },
];

const FAT_MAGIC: uint32 = 0xcafebabe;
const FAT_ALIGN_LOG2: uint32 = 3;
const FAT_ALIGN: int32 = 8;
const FAT_LIMIT: int32 = 0x40000000;
const ARCHIVE_MAGIC = "!<arch>\n";

function putBigEndian(data: Buffer, at: int32, value: uint32): void {
	for (let i: int32 = 0; i < 4; i += 1) {
		data[at + i] = ((value >> ((24 - i * 8) as uint32)) & 255) as uint8;
	}
}

function isArchive(bytes: Buffer): boolean {
	const magic = Buffer.fromString(ARCHIVE_MAGIC, "utf8");
	if (bytes.length < magic.length) { return false; }
	for (let i: int32 = 0; i < (magic.length as int32); i += 1) {
		if (bytes[i] != magic[i]) { return false; }
	}
	return true;
}

export function universalArchive(
	slices: DarwinSlice[], archives: Buffer[],
): Result<Buffer, string> {
	if (slices.length == 0 || slices.length != archives.length) {
		return Result.err("a universal archive needs one archive per slice");
	}
	const header = Buffer.alloc(8 + 20 * (slices.length as int32));
	putBigEndian(header, 0, FAT_MAGIC);
	putBigEndian(header, 4, slices.length as uint32);
	const offsets: int32[] = [];
	let end = header.length as int32;
	for (let i: int32 = 0; i < slices.length; i += 1) {
		if (!isArchive(archives[i])) {
			return Result.err("the " + slices[i].arch + " slice is not an ar archive");
		}
		if (archives[i].length > FAT_LIMIT - end - FAT_ALIGN) {
			return Result.err("a universal archive of builtins stays under 1 GiB");
		}
		const offset = end + (FAT_ALIGN - end % FAT_ALIGN) % FAT_ALIGN;
		const entry: int32 = 8 + 20 * i;
		putBigEndian(header, entry, slices[i].cpuType);
		putBigEndian(header, entry + 4, slices[i].cpuSubtype);
		putBigEndian(header, entry + 8, offset as uint32);
		putBigEndian(header, entry + 12, archives[i].length as uint32);
		putBigEndian(header, entry + 16, FAT_ALIGN_LOG2);
		offsets.push(offset);
		end = offset + (archives[i].length as int32);
	}
	let data = header;
	for (let i: int32 = 0; i < slices.length; i += 1) {
		const padding = Buffer.alloc(offsets[i] - (data.length as int32));
		data = Buffer.concat(Buffer.concat(data, padding), archives[i]);
	}
	return Result.ok(data);
}

export function darwinBuiltinsTarget(slice: DarwinSlice): string {
	return "clang_rt.builtins_" + slice.arch + "_osx";
}

function darwinRuntimeArguments(sysroot: string, sdkVersion: string): string[] {
	const args: string[] = [
		"-DCMAKE_SYSTEM_NAME=Darwin",
		"-DCMAKE_TRY_COMPILE_TARGET_TYPE=STATIC_LIBRARY",
		"-DCMAKE_OSX_SYSROOT=" + sysroot,
		"-DDARWIN_macosx_CACHED_SYSROOT=" + sysroot,
		"-DDARWIN_macosx_OVERRIDE_SDK_VERSION=" + sdkVersion,
		"-DCMAKE_OSX_DEPLOYMENT_TARGET=" + MINIMUM_MACOS_VERSION,
		"-DLLVM_ENABLE_RUNTIMES=compiler-rt", "-DLLVM_INCLUDE_TESTS=OFF",
		"-DCOMPILER_RT_INCLUDE_TESTS=OFF",
	];
	for (const name of [
		"XRAY", "LIBFUZZER", "PROFILE", "CTX_PROFILE", "MEMPROF", "ORC", "GWP_ASAN",
	]) {
		args.push("-DCOMPILER_RT_BUILD_" + name + "=OFF");
	}
	for (const name of ["IOS", "WATCHOS", "TVOS", "XROS"]) {
		args.push("-DCOMPILER_RT_ENABLE_" + name + "=OFF");
	}
	return args;
}

export function darwinBuiltinsArguments(
	sysroot: string, sdkVersion: string, flags: string,
): string[] {
	const archs: string[] = [];
	for (const slice of DARWIN_SLICES) { archs.push(slice.arch); }
	return [
		...darwinRuntimeArguments(sysroot, sdkVersion),
		"-DDARWIN_osx_BUILTIN_ARCHS=" + archs.join(";"),
		// compiler-rt's CMake empties CMAKE_C_FLAGS for its macOS builtins; the per-configuration flags survive.
		"-DCMAKE_C_FLAGS_RELEASE=-O3 -DNDEBUG " + flags,
		"-DCMAKE_ASM_FLAGS_RELEASE=" + flags,
		"-DCOMPILER_RT_BUILD_SANITIZERS=OFF",
	];
}

// One architecture a build: for two, CMake hands clang both -arch flags and clang joins the objects with lipo.
export function darwinUbsanMinimalArguments(
	sysroot: string, sdkVersion: string, slice: DarwinSlice,
): string[] {
	return [
		...darwinRuntimeArguments(sysroot, sdkVersion),
		"-DDARWIN_osx_ARCHS=" + slice.arch, "-DDARWIN_osx_BUILTIN_ARCHS=" + slice.arch,
		"-DCOMPILER_RT_BUILD_BUILTINS=OFF", "-DCOMPILER_RT_BUILD_SANITIZERS=ON",
		"-DCOMPILER_RT_SANITIZERS_TO_BUILD=ubsan_minimal",
	];
}

export function declaresSdkVersion(availabilityVersions: string, sdkVersion: string): boolean {
	const name = "__MAC_" + sdkVersion.replaceAll(".", "_");
	for (const line of availabilityVersions.split("\n")) {
		const words = line.trim().split(" ").filter((word: string): boolean => word != "");
		if (words.length >= 2 && words[0] == "#define" && words[1] == name) { return true; }
	}
	return false;
}
