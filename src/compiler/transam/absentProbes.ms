export class TaAbsentProbes {
	depth: int32;
	revision: int32;
	paths: HashSet<string>;
	diskProbes: int32;
	readBound: HashSet<int32>;
	moduleResolutions: int32;
}

export function createAbsentProbes(): TaAbsentProbes {
	return {
		depth: 0,
		revision: -1,
		paths: new HashSet<string>(),
		diskProbes: 0,
		readBound: new HashSet<int32>(),
		moduleResolutions: 0,
	};
}

export function enterCheckProbes(probes: TaAbsentProbes): void {
	probes.depth += 1;
}

export function leaveCheckProbes(probes: TaAbsentProbes): void {
	if (probes.depth <= 0) {
		throw new Error("internal: leaveCheckProbes without a check in progress");
	}
	probes.depth -= 1;
	if (probes.depth == 0) {
		probes.paths = new HashSet<string>();
		probes.readBound = new HashSet<int32>();
	}
}

function inCheckAt(probes: TaAbsentProbes, revision: int32): boolean {
	if (probes.depth == 0) {
		return false;
	}
	if (probes.revision != revision) {
		probes.revision = revision;
		probes.paths = new HashSet<string>();
		probes.readBound = new HashSet<int32>();
	}
	return true;
}

export function knownAbsentAt(
	probes: TaAbsentProbes,
	path: string,
	revision: int32,
): boolean {
	return inCheckAt(probes, revision) && probes.paths.has(path);
}

export function recordAbsentAt(
	probes: TaAbsentProbes,
	path: string,
	revision: int32,
): void {
	if (inCheckAt(probes, revision)) {
		probes.paths.add(path);
	}
}

export function boundOnReadAt(
	probes: TaAbsentProbes,
	fileId: int32,
	revision: int32,
): boolean {
	return inCheckAt(probes, revision) && probes.readBound.has(fileId);
}

export function recordBoundOnReadAt(
	probes: TaAbsentProbes,
	fileId: int32,
	revision: int32,
): void {
	if (inCheckAt(probes, revision)) {
		probes.readBound.add(fileId);
	}
}

export function recordDiskProbe(probes: TaAbsentProbes): void {
	probes.diskProbes += 1;
}

export function recordModuleResolution(probes: TaAbsentProbes): void {
	probes.moduleResolutions += 1;
}

test "an absent path is known only inside the check and at the revision it was probed at" {
	const probes = createAbsentProbes();
	recordAbsentAt(probes, "/a.ms", 3);
	assert !knownAbsentAt(probes, "/a.ms", 3);
	enterCheckProbes(probes);
	recordAbsentAt(probes, "/a.ms", 3);
	assert knownAbsentAt(probes, "/a.ms", 3);
	assert !knownAbsentAt(probes, "/b.ms", 3);
	enterCheckProbes(probes);
	assert knownAbsentAt(probes, "/a.ms", 3);
	leaveCheckProbes(probes);
	assert knownAbsentAt(probes, "/a.ms", 3);
	assert !knownAbsentAt(probes, "/a.ms", 4);
	recordAbsentAt(probes, "/a.ms", 4);
	leaveCheckProbes(probes);
	assert !knownAbsentAt(probes, "/a.ms", 4);
	enterCheckProbes(probes);
	assert !knownAbsentAt(probes, "/a.ms", 4);
	leaveCheckProbes(probes);
}

test "a module read for its bind is known read only inside the check and at the revision it was read at" {
	const probes = createAbsentProbes();
	recordBoundOnReadAt(probes, 7, 3);
	assert !boundOnReadAt(probes, 7, 3);
	enterCheckProbes(probes);
	recordBoundOnReadAt(probes, 7, 3);
	assert boundOnReadAt(probes, 7, 3);
	assert !boundOnReadAt(probes, 8, 3);
	assert !boundOnReadAt(probes, 7, 4);
	recordBoundOnReadAt(probes, 7, 4);
	leaveCheckProbes(probes);
	assert !boundOnReadAt(probes, 7, 4);
}

test "leaving a check that was never entered is an internal error" {
	let message = "";
	try {
		leaveCheckProbes(createAbsentProbes());
	} catch (e) {
		message = (e as Error).message;
	}
	assert message.contains("without a check in progress"), message;
}
