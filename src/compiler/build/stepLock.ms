// An exclusive lock on a step's key, held while one builder looks the key up, runs the step and publishes its
// output, so a second builder of the same key waits and then finds it stored. The OS drops the lock when its holder
// ends, so a builder that is killed leaves no lock behind.

when (windows) {
	@include("windows.h");
	@include("io.h");
	@include("fcntl.h");
	@include("sys/locking.h");
	@include("sys/stat.h");
	@include("errno.h");

	import { widePath, freeWide } from "std/fs/widePath";

	@threadLocal extern let errno: int32;
	extern const EACCES: int32;
	extern const _O_RDWR: int32;
	extern const _O_CREAT: int32;
	extern const _O_NOINHERIT: int32;
	extern const _S_IREAD: int32;
	extern const _S_IWRITE: int32;
	extern const _LK_NBLCK: int32;
	extern function cWopen(path: Ptr<uint16>, flags: int32, mode: int32): int32 from "_wopen";
	extern function cLocking(fd: int32, mode: int32, bytes: int32): int32 from "_locking";
	extern function cClose(fd: int32): int32 from "_close";
	extern function cSleep(ms: uint32): void from "Sleep";

	function pause(ms: int32): void {
		cSleep(ms as uint32);
	}

	function openLock(path: string): int32 {
		const wide = widePath(path);
		if (wide == null) return -1;
		const fd = cWopen(wide!, _O_RDWR | _O_CREAT | _O_NOINHERIT, _S_IREAD | _S_IWRITE);
		freeWide(wide);
		return fd;
	}

	function heldElsewhere(fd: int32): boolean {
		if (cLocking(fd, _LK_NBLCK, 1) == 0) return false;
		if (errno == EACCES) return true;
		throw new Error(`cannot lock a step's key (errno ${errno})`);
	}
} else {
	@include("fcntl.h");
	@include("sys/file.h");
	@include("unistd.h");
	@include("errno.h");

	@threadLocal extern let errno: int32;
	extern const EWOULDBLOCK: int32;
	extern const O_RDWR: int32;
	extern const O_CREAT: int32;
	extern const O_CLOEXEC: int32;
	extern const LOCK_EX: int32;
	extern const LOCK_NB: int32;
	extern function cOpen(path: cstring, flags: int32, mode: int32): int32 from "open";
	extern function cFlock(fd: int32, operation: int32): int32 from "flock";
	extern function cClose(fd: int32): int32 from "close";
	extern function cUsleep(us: uint32): int32 from "usleep";

	function pause(ms: int32): void {
		cUsleep((ms * 1000) as uint32);
	}

	function openLock(path: string): int32 {
		return cOpen(path as cstring, O_RDWR | O_CREAT | O_CLOEXEC, 420);
	}

	function heldElsewhere(fd: int32): boolean {
		if (cFlock(fd, LOCK_EX | LOCK_NB) == 0) return false;
		if (errno == EWOULDBLOCK) return true;
		throw new Error(`cannot lock a step's key (errno ${errno})`);
	}
}

// The held lock's handle, or -1 when another builder holds it.
export function tryLockStep(path: string): int32 {
	const fd = openLock(path);
	if (fd < 0) throw new Error(`cannot open the step lock ${path} (errno ${errno})`);
	try {
		if (!heldElsewhere(fd)) return fd;
	} catch (e) {
		cClose(fd);
		throw e;
	}
	cClose(fd);
	return -1;
}

export function unlockStep(lock: int32): void {
	cClose(lock);
}

// How long a builder waits before it tries a held lock again.
export function pauseForStepLock(): void {
	pause(20);
}
