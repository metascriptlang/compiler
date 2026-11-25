// msc login / msc logout — GitHub device-flow OAuth + registry token.
//
// Device flow (RFC 8628):
// 1. POST github.com/login/device/code → device_code + user_code + verification_uri
// 2. Display user_code + URL to user
// 3. Poll github.com/login/oauth/access_token every <interval> seconds
// 4. Exchange GitHub token for registry token via POST /auth/github/token
// 5. Store registry token at ~/.metascript/credentials

import { HttpResponse } from "std/http/types";
import { HttpError } from "std/http/errors";
import { createHeaders, setHeader } from "std/http/headers";
import { sleepAsync } from "std/core/promise";
import { JsonKind, parseJson, stringify } from "std/core/json";
import { registryRequest } from "./registry";
import { extractJsonField } from "./json";
import { loadToken, saveToken, deleteToken, credentialsErrorMessage } from "./credentials";

const GITHUB_CLIENT_ID = "Ov23liXkaph4TDPP19yd";

// Parse a URL-encoded key=value pair from a &-separated response.
function parseUrlEncoded(response: string, key: string): string {
	let pos = 0;
	while (pos < response.length) {
		// Find next &
		let end = pos;
		while (end < response.length && response.charAt(end) != "&") end = end + 1;

		const pair = response.slice(pos, end);
		// Find = in this pair
		let eq = 0;
		while (eq < pair.length && pair.charAt(eq) != "=") eq = eq + 1;
		if (eq < pair.length) {
			const k = pair.slice(0, eq);
			const v = pair.slice(eq + 1, pair.length);
			if (k == key) return v;
		}
		pos = end + 1;
	}
	return "";
}

// Simple percent-decode for verification_uri (%3A → :, %2F → /)
function percentDecode(s: string): string {
	let result = "";
	let i = 0;
	while (i < s.length) {
		if (s.charAt(i) == "%" && i + 2 < s.length) {
			const hi = s.charAt(i + 1);
			const lo = s.charAt(i + 2);
			if (hi == "3" && lo == "A") { result = result + ":"; i = i + 3; }
			else if (hi == "2" && lo == "F") { result = result + "/"; i = i + 3; }
			else if (hi == "3" && lo == "D") { result = result + "="; i = i + 3; }
			else if (hi == "2" && lo == "6") { result = result + "&"; i = i + 3; }
			else { result = result + s.charAt(i); i = i + 1; }
		} else {
			result = result + s.charAt(i);
			i = i + 1;
		}
	}
	return result;
}

// HTTPS POST — uses fetchSync() with auto TLS from URL.
function httpsPost(host: string, path: string, body: string, contentType: string): Result<HttpResponse, HttpError> {
	const headers = createHeaders();
	setHeader(headers, "content-type", contentType);
	return fetchSync("https://" + host + path, {
		method: "POST",
		body: body,
		headers: headers,
		timeout: 30000,
		maxRedirects: 0,
	});
}

const DEFAULT_POLL_SECONDS: int32 = 5;
const MAX_POLL_SECONDS: int32 = 60;
const SLOW_DOWN_SECONDS: int32 = 5;

// Seconds between polls: the server's "interval" field, or the default when it is
// missing or not a positive number; capped so a bad value cannot stall the login.
export function pollIntervalSeconds(raw: string): int32 {
	const seconds = raw.parseInt();
	if (seconds < 1) return DEFAULT_POLL_SECONDS;
	if (seconds > MAX_POLL_SECONDS) return MAX_POLL_SECONDS;
	return seconds as int32;
}

export async function cmdLogin(projectRoot: string): Promise<boolean> {
	const _pr = projectRoot;
	const existing = loadToken();
	if (existing != "") {
		console.log("already logged in (token at ~/.metascript/credentials)");
		console.log("run `msc logout` first to re-authenticate");
		return true;
	}

	console.log("MetaScript Registry Login");
	console.log("");

	// Step 1: Request device code from GitHub
	console.log("Requesting device code from GitHub...");
	const deviceBody = "client_id=" + GITHUB_CLIENT_ID + "&scope=read:user";
	const deviceResult = httpsPost("github.com", "/login/device/code", deviceBody, "application/x-www-form-urlencoded");

	if (!deviceResult.ok) {
		console.log("error: failed to connect to GitHub: " + deviceResult.error.message);
		return false;
	}

	const deviceResp = deviceResult.value;
	if (deviceResp.status != 200) {
		console.log(`error: GitHub returned HTTP ${deviceResp.status}`);
		return false;
	}

	const deviceCode = parseUrlEncoded(deviceResp.text(), "device_code");
	const userCode = parseUrlEncoded(deviceResp.text(), "user_code");
	const verificationUri = percentDecode(parseUrlEncoded(deviceResp.text(), "verification_uri"));
	let interval = pollIntervalSeconds(parseUrlEncoded(deviceResp.text(), "interval"));

	if (deviceCode == "" || userCode == "") {
		console.log("error: invalid response from GitHub");
		console.log(deviceResp.text());
		return false;
	}

	// Step 2: Display instructions
	console.log("");
	console.log("1. Open this URL in your browser:");
	const uri = verificationUri != "" ? verificationUri : "https://github.com/login/device";
	console.log(`   ${uri}`);
	console.log("");
	console.log("2. Enter this code:");
	console.log(`   ${userCode}`);
	console.log("");
	console.log("Waiting for authorization...");

	// Step 3: Poll for access token
	let attempts = 0;
	const maxAttempts = 60;
	let githubToken = "";

	while (attempts < maxAttempts && githubToken == "") {
		await sleepAsync(interval * 1000);

		const pollBody = "client_id=" + GITHUB_CLIENT_ID + "&device_code=" + deviceCode + "&grant_type=urn:ietf:params:oauth:grant-type:device_code";
		const pollResult = httpsPost("github.com", "/login/oauth/access_token", pollBody, "application/x-www-form-urlencoded");

		if (pollResult.ok && pollResult.value.status == 200) {
			const body = pollResult.value.text();
			const token = parseUrlEncoded(body, "access_token");
			if (token != "") {
				githubToken = token;
			} else {
				const err = parseUrlEncoded(body, "error");
				if (err == "slow_down") { interval = interval + SLOW_DOWN_SECONDS; }
				else if (err == "expired_token") {
					console.log("\nerror: device code expired — please try again");
					return false;
				} else if (err == "access_denied") {
					console.log("\nerror: authorization denied");
					return false;
				}
				// authorization_pending — keep polling
			}
		}
		attempts = attempts + 1;
	}

	if (githubToken == "") {
		console.log("\nerror: timed out waiting for authorization");
		return false;
	}

	console.log("\nGitHub authorized! Exchanging for registry token...");

	// Step 4: Exchange GitHub token for registry token
	const authBody = JSON.stringify({ github_token: githubToken });
	const authResult = registryRequest("POST", "/auth/github/token", authBody, "", "application/json");

	if (!authResult.ok) {
		console.log("error: failed to connect to registry");
		return false;
	}

	if (authResult.value.status != 200) {
		console.log(`error: registry returned HTTP ${authResult.value.status}`);
		return false;
	}

	const registryToken = extractJsonField(authResult.value.text(), "token");
	const username = extractJsonField(authResult.value.text(), "username");

	if (registryToken == "") {
		console.log("error: invalid response from registry");
		return false;
	}

	// Step 5: Store token
	const saved = saveToken(registryToken);
	if (!saved.ok) {
		console.log("error: failed to save credentials: " + credentialsErrorMessage(saved.error));
		return false;
	}

	const user = username != "" ? username : "unknown";
	console.log(`\nLogged in as @${user}`);
	console.log("You can now publish packages with `msc publish`");
	return true;
}

export function cmdLogout(): boolean {
	const existing = loadToken();
	if (existing == "") {
		console.log("not logged in");
		return true;
	}

	// Step 1: Try to revoke server-side. Ask /auth/me for the token id, then
	// DELETE /auth/tokens/:id. If the network is unreachable or the token is
	// already rejected, we still fall through to truncate the local file —
	// the credentials file is the authoritative ticket, server revoke is an
	// additional guarantee.
	const meResult = registryRequest("GET", "/auth/me", "", existing);

	let revoked = false;
	if (meResult.ok && meResult.value.status == 200) {
		const tokenId = extractJsonField(meResult.value.text(), "tokenId");
		if (tokenId != "") {
			const delResult = registryRequest("DELETE", "/auth/tokens/" + tokenId, "", existing);
			if (delResult.ok && delResult.value.status >= 200 && delResult.value.status < 300) {
				revoked = true;
			}
		}
	}

	// Step 2: Always truncate local credentials, even if server revoke failed.
	const removed = deleteToken();
	if (!removed.ok) {
		const reason = credentialsErrorMessage(removed.error);
		console.log("error: failed to remove credentials: " + reason);
		return false;
	}

	if (revoked) {
		console.log("logged out (token revoked server-side and removed locally)");
	} else {
		console.log("logged out (token removed locally)");
		console.log("warning: could not revoke server-side — the token will remain valid until it expires (90 days)");
	}
	return true;
}

// msc whoami — verify the stored token against the registry and print the user.
//
// Exit behavior (matches npm/pnpm whoami):
//   0 → authenticated (prints "username" or JSON user object)
//   1 → not logged in, or token rejected/expired, or network error
//
// Flags:
//   --json    Print the full user object instead of just the username.
// The `user` object of a /auth/me response as compact JSON; the body itself when it has none.
function userObjectJson(body: string): string {
	const parsed = parseJson(body);
	if (!parsed.ok || parsed.value.kind != JsonKind.Object) return body;
	const user = parsed.value.getDynamicField("user");
	if (user.kind != JsonKind.Object) return body;
	return stringify(user);
}

export function cmdWhoami(args: string[]): boolean {
	const token = loadToken();
	if (token == "") {
		console.log("not logged in");
		console.log("run `msc login` to authenticate");
		return false;
	}

	let jsonOutput = false;
	let i = 0;
	while (i < args.length) {
		if (args[i] == "--json") jsonOutput = true;
		i = i + 1;
	}

	const result = registryRequest("GET", "/auth/me", "", token);

	if (!result.ok) {
		console.log("error: couldn't reach registry: " + result.error.message);
		return false;
	}

	if (result.value.status == 401) {
		console.log("error: token rejected by registry (expired or revoked)");
		console.log("run `msc login` to re-authenticate");
		return false;
	}

	if (result.value.status != 200) {
		console.log("error: registry returned HTTP " + result.value.status.toString());
		return false;
	}

	// Response shape: { "user": { "username", "displayName", "avatarUrl", "githubUrl" } }
	const body = result.value.text();
	if (jsonOutput) {
		console.log(userObjectJson(body));
		return true;
	}

	const username = extractJsonField(body, "username");
	if (username == "") {
		console.log("error: unexpected response from registry");
		return false;
	}
	console.log(username);
	return true;
}

test "the whoami user object survives a closing brace inside a value" {
	const user = userObjectJson("{\"user\":{\"username\":\"a\",\"displayName\":\"x}y\"}}");
	assert user == "{\"username\":\"a\",\"displayName\":\"x}y\"}";
	assert userObjectJson("{\"other\":1}") == "{\"other\":1}";
	assert userObjectJson("nope") == "nope";
}

test "the poll interval follows the server" {
	assert pollIntervalSeconds("10") == 10;
	assert pollIntervalSeconds("1") == 1;
}

test "a missing or unusable poll interval falls back to the default" {
	assert pollIntervalSeconds("") == 5;
	assert pollIntervalSeconds("0") == 5;
	assert pollIntervalSeconds("-3") == 5;
	assert pollIntervalSeconds("soon") == 5;
}

test "a very long poll interval is capped" {
	assert pollIntervalSeconds("3600") == 60;
	assert pollIntervalSeconds("99999999999999") == 60;
}
