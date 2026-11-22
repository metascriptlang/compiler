type Status = "granted" | "denied" | "undetermined";

interface Permission {
	status: Status;
	granted: boolean;
	canAskAgain: boolean;
	expires: string;
}

interface Device {
	name: string;
	connected: boolean;
	battery: number;
	serial: string;
	paired: boolean;
	status: Status;
}

interface Grant {
	status: Status;
	granted: boolean;
}

function permission(status: string): Permission {
	return { status: status as Status, granted: status === "granted", canAskAgain: true, expires: "never" };
}

async function askPermission(): Promise<Permission> { return permission("granted"); }

function device(status: string): Device {
	return { name: "mic", connected: true, battery: 80, serial: "s-1", paired: false, status: status as Status };
}

async function askGrant(): Promise<Grant> { return { status: "undetermined" as Status, granted: false }; }

test "assertMessageNarrowedToNever: a literal-union field read after an await is the message" {
	const mic = await askPermission();
	assert mic.status === "granted" || mic.status === "denied" || mic.status === "undetermined", mic.status;
	assert mic.granted === (mic.status === "granted"), "granted follows the status";
}

test "assertMessageNarrowedToNever: the last field of a wider interface without an await is the message" {
	const mic = device("denied");
	assert mic.status === "granted" || mic.status === "denied" || mic.status === "undetermined", mic.status;
	assert mic.status === "denied";
}

test "assertMessageNarrowedToNever: the field of a two-field interface read after an await is the message" {
	const grant = await askGrant();
	assert grant.status === "granted" || grant.status === "denied" || grant.status === "undetermined", grant.status;
	assert grant.status === "undetermined";
}
