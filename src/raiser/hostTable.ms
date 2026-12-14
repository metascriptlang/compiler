// Raiser VM — Host function table: the std bridges every Raiser run gets, compile-time or loaded
//
// Registers wrappers for the std/* native externs Raiser can call from
// bytecode via the `CallHost` opcode into one table (`registerRuntimeHosts`). An
// `addRuntimeHost` bridge unboxes its RaiserValue arguments, boxes its return,
// and reaches objects, arrays and bytes through the heaps vmHandleCallHost
// publishes via setActiveHostHeaps. An `addRuntimeInPlace` bridge reads and
// writes only the VM it is handed (`hostArg*` / `hostReturn*`); nothing is
// published for it.
//
// For natives that use the errno-poll pattern (`msFsReadFile` + `msFsLastErrno`),
// the bridge stores last-error in its table's slots (`HostSlots`) that the
// matching getter bridge returns. Mirrors the C runtime contract exactly.
//
// Naming: registry key matches the C extern name (`msFsExists`, etc.) — that
// is what `Symbol.nativeName` carries through to codegen. The
// bridge itself can call any equivalent MS-level wrapper available in the
// current host.
//
// The table is hand-maintained: a new `extern function msXxx(...)` in std/* that
// Raiser must call needs its bridge function and its registration here.

import {
	RaiserValue, RaiserValueKind, RaiserObjectHeap, RaiserArrayHeap, raiserNil,
	heapObjectFieldCount, heapObjectFieldNameAt, heapObjectFieldValueAt, heapObjectGetField, heapObjectClass, ARITY_ADAPTER_LAYOUT,
	heapArrayLen, heapArrayGet, heapStringText, heapAllocArray, heapArrayPush, heapAllocStoredString, rcIncref, raiserArray,
	raiserObject, raiserInt, createStructHeap, createArrayHeap, raiserEqual, stringBytesHandle, setStringBytesHandle,
	heapAllocBytesOf, heapArrayAssignBytes, heapAllocStringOfBytes, asciiCharString,
} from "./value";
import {
	RaiserVM, addRuntimeInPlace, hostArg, hostArgCount, hostArgFloat, hostArgInt, hostArgString, hostArgBytes, hostArgText,
	hostReturn, hostReturnFloat, hostReturnInt, hostReturnString, hostReturnBool, hostReturnBytesToFill, hostReturnTextToFill,
	HostPromise, hostPromise, hostPromiseValue, resolveHostPromise,
} from "./vm";
import { copyBytes } from "./memory";
import {
	RaiserHostFn, HostCapability, HostRoutines, HostSlots, CompileTimeObserver, addRuntimeHost, registerHostFn, routeHostIn, createHostRoutines, activeHostRoutines, setActiveHostRoutines, setActiveHostHeaps,
	activeHostObjectHeap, activeHostArrayHeap, activeProgramArgv, activeSelfCommand, raiseFromHost,
} from "./hostRegistry";
import {
	unboxString, unboxInt, unboxFloat, unboxBool,
	boxString, boxInt, boxFloat, boxBool,
	RaiserHostValue, hostValue, hostString, hostObject, hostArray, returnToVm, copyToHost,
} from "./marshal";
import { ADAPTEE_FIELD } from "./marshal";
import { isNodeWireMetaField, allocWireObject, wireGet, wireSet, WIRE_UNION } from "./wire";
import { registerBigIntKernels } from "./bigintHost";
import { registerNativeMapKernels } from "./nativeMap";

import {
	exists, isFile, isDir, isExecutable, fileSize, modifiedTime, realpath,
	readFile, readFileBytes, writeFile, appendFile, changeStamp, changedTime,
	mkdir, rmdir, remove, rename, symlink, readDir,
	ensureDir, removeAll, copyFile, cwd, env, execPath,
} from "../utils/system";
import { writeFileBytes, writeFileExclusive, copyFileExclusive, chmod, mkdirExclusive, readLines, writeLines } from "std/fs";
import { platform, arch, pid as ownPid, env as machineEnv, envPairs, argv, execFile, execFileResult } from "std/process";
import { readLine, readBytes, writeStdout, writeStderr, stdinHasData, stdinDisableBuffering } from "std/io";
import { utf8String, findBytesFrom, byteEqAt, asciiWords } from "std/core/string/bytes";
import { wellFormedPrefix } from "std/core/string/utf8Repair";
import { rawString } from "std/core/buffer/bytes";
import { asyncCheck } from "std/core/promise";
import {
	WsClient, ConnectOptions, WsMessage, WsError, WsState, wsClosed,
	connect as wsConnect, connectSync as wsConnectSync,
	sendText as wsSendText, sendBinary as wsSendBinary, sendTextSync as wsSendTextSync, sendBinarySync as wsSendBinarySync,
	recv as wsRecv, recvSync as wsRecvSync, close as wsClose, closeSync as wsCloseSync,
	stringToBytes as wsStringToBytes, bytesToString as wsBytesToString,
} from "std/core/websocket";
import { performance } from "std/core/performance";
import { fromCodePoint } from "std/core/string";
import { asciiLower, asciiUpper, isSpaceByte, repeat, reverse, equalsIgnoreCase } from "std/core/string/shared";
import { resolveRuntimeDir } from "../utils/path";
import { join, resolve } from "std/fs/path";
import { IoError, IoErrorKind } from "std/io/errors";
import { ChildCore, spawnChild, spawnUnsupported, runInherited } from "std/process/native";
import { ExecFileResult } from "std/process/outcome";
import { captureKey, decodeCapture, runCapture } from "./processCapture";
import { FetchOptions, HttpResponse, HttpError, fetch, fetchSync } from "std/core/fetch";
import { ZipReader, ZipWriter } from "std/compress/zip";
import { HashAlgorithm, init as cryptoInit, cleanup as cryptoCleanup, encodedHash, digestSync, isHashSupported } from "std/crypto/pure/coreNative";
import { randomInto } from "std/crypto/pure/random";
import { bytesOf } from "std/crypto/pure/bytes";
import { wipeBytes } from "std/crypto/pure/secret";
import { ed25519PublicFromSeed, ed25519Sign, ed25519Verify } from "std/crypto/pure/ed25519";


export function observeCompileTime(routines: HostRoutines, observer: CompileTimeObserver | null): void {
	const slots = routines.slots;
	slots.compileTime = observer;
}

function registerCompileTimeRead(slots: HostSlots, path: string): void {
	if (slots.compileTime != null) slots.compileTime!.read(path);
}

function registerCompileTimeEnv(slots: HostSlots, name: string): void {
	if (slots.compileTime != null) slots.compileTime!.env(name);
}

function registerCompileTimeProcess(slots: HostSlots): void {
	if (slots.compileTime != null) slots.compileTime!.process();
}

// A process run named whole by its arguments: a build records it so a later build can run it again and compare.
function compileTimeCapture(slots: HostSlots, kind: string, args: string[]): ExecFileResult {
	const key = captureKey(kind, args);
	const run = (): string => runCapture(key);
	return decodeCapture(slots.compileTime != null ? slots.compileTime!.capture(key, run) : run());
}

// --- Errno-poll state ---
// The C runtime sets a thread-local errno after each fallible operation and
// callers poll it via `msFsLastErrno()` / `msProcSpawnGet*()`. Bridges
// emulate that contract with module-local slots. Non-zero = error; the MS
// wrapper sees this and constructs the matching Result.err(...).


function _setFsErrno(slots: HostSlots, ioErrKind: IoErrorKind): void {
	// Coarse mapping. The MS wrapper uses `ioErrorFromErrno` which maps these
	// back to IoErrorKind. Exact errno values are platform-dependent but the
	// MS layer only checks `!== 0`, so any non-zero suffices. `+ 1` shift so
	// IoErrorKind.NotFound (= 0) doesn't collide with the success sentinel.
	slots.lastFsErrno = (ioErrKind as number) + 1;
}

// Helper: convert Result<void, IoError> into the rv+errno contract used by the
// C runtime's mutating fs functions. The C ABI is **1 = ok, 0 = failure** with
// errno populated (the fs runtime's C entries before they moved to std/fs: every mutating
// entry returns 1.0 on success), and the MS wrappers test for exactly that
// (`if (msFsMkdir(path) === 1)`, std/fs/index.cms). Shared by
// mkdir/rmdir/remove/rename/chmod/writeFileMode.
// `errKind` is only consulted when `ok` is false — pass IoErrorKind.NotFound
// as a placeholder on the success path.
function _fsResultToInt(slots: HostSlots, ok: boolean, errKind: IoErrorKind): RaiserValue {
	if (ok) { slots.lastFsErrno = 0; return boxInt(1); }
	_setFsErrno(slots, errKind);
	return boxInt(0);
}

// --- Std routines the VM runs through their host implementation ---

function _vmIoError(e: IoError): RaiserHostValue {
	return hostObject(["kind", "path", "message"], [hostValue(boxInt(e.kind as number)), hostString(e.path), hostString(e.message)]);
}

function _toVm(v: RaiserHostValue): RaiserValue {
	const arrays = activeHostArrayHeap();
	const objects = activeHostObjectHeap();
	if (arrays == null || objects == null) throw new Error("internal: a std routine callback ran with no active VM heaps");
	return returnToVm(arrays, objects, v);
}

function _vmFailure(e: IoError): RaiserHostValue {
	return hostObject(["ok", "error"], [hostValue(boxBool(false)), _vmIoError(e)]);
}

function _vmSuccess(value: RaiserHostValue): RaiserHostValue {
	return hostObject(["ok", "value"], [hostValue(boxBool(true)), value]);
}

function _vmStrings(items: string[]): RaiserHostValue {
	return hostArray(items.map((item: string): RaiserHostValue => hostString(item)));
}

function _vmVoidValue(r: Result<void, IoError>): RaiserHostValue {
	return r.ok ? hostObject(["ok"], [hostValue(boxBool(true))]) : _vmFailure(r.error);
}

function _vmVoidResult(r: Result<void, IoError>): RaiserValue {
	return _toVm(_vmVoidValue(r));
}

function _vmStringResult(r: Result<string, IoError>): RaiserValue {
	return _toVm(r.ok ? _vmSuccess(hostString(r.value)) : _vmFailure(r.error));
}

function _vmStringsResult(r: Result<string[], IoError>): RaiserValue {
	return _toVm(r.ok ? _vmSuccess(_vmStrings(r.value)) : _vmFailure(r.error));
}

function _hostValueOf(v: RaiserValue): RaiserHostValue {
	const arrays = activeHostArrayHeap();
	const objects = activeHostObjectHeap();
	if (arrays == null || objects == null) throw new Error("internal: a std routine callback ran with no active VM heaps");
	return copyToHost(arrays, objects, v);
}

function _hostTexts(items: RaiserHostValue): string[] {
	const result: string[] = [];
	for (let i: int32 = 0; i < items.length(); i += 1) result.push(items.at(i).text());
	return result;
}

function _hostStrings(v: RaiserValue): string[] {
	return _hostTexts(_hostValueOf(v));
}

function _readForBuild(slots: HostSlots, path: string): string {
	registerCompileTimeRead(slots, resolve(path, cwd()));
	return path;
}

function _stdFsReadFile(slots: HostSlots, args: RaiserValue[]): RaiserValue {
	return _vmStringResult(readFile(_readForBuild(slots, unboxString(args[0]))));
}

function _stdFsReadRaw(slots: HostSlots, args: RaiserValue[]): RaiserValue {
	const r = readFileBytes(_readForBuild(slots, unboxString(args[0])));
	return _toVm(r.ok ? _vmSuccess(hostString(rawString(r.value))) : _vmFailure(r.error));
}

function _stdFsReadLines(slots: HostSlots, args: RaiserValue[]): RaiserValue {
	return _vmStringsResult(readLines(_readForBuild(slots, unboxString(args[0]))));
}

function _stdFsReadDir(args: RaiserValue[]): RaiserValue {
	return _toVm(_vmStrings(readDir(unboxString(args[0]))));
}

function _stdFsWriteFile(args: RaiserValue[]): RaiserValue {
	return _vmVoidResult(writeFile(unboxString(args[0]), unboxString(args[1])));
}

function _stdFsWriteFileBytes(vm: RaiserVM): void {
	const path = hostArgString(vm, 0);
	const bytes = hostArgBytes(vm, 1);
	const content = Buffer.allocUnsafe(bytes.len as number);
	copyBytes(bufferData(content) as int64, bytes.at, bytes.len);
	hostReturn(vm, returnToVm(vm.arrayHeap, vm.objectHeap, _vmVoidValue(writeFileBytes(path, content))));
}

@include("runtime/core/buffer.h");
function bufferData(bytes: Readonly<Span<uint8>>): Readonly<Ptr<uint8>> {
	return (bytes as Readonly<Ptr<void>>) as Readonly<Ptr<uint8>>;
}

function _vmBytesText(bytes: Readonly<Span<uint8>>): RaiserValue {
	const heap = activeHostArrayHeap();
	if (heap == null) throw new Error("internal: a std routine callback ran with no active VM heaps");
	return heapAllocStringOfBytes(heap, bufferData(bytes) as int64, bytes.length as int64);
}

function _stdFsAppendFile(args: RaiserValue[]): RaiserValue {
	return _vmVoidResult(appendFile(unboxString(args[0]), unboxString(args[1])));
}

function _stdFsWriteLines(args: RaiserValue[]): RaiserValue {
	return _vmVoidResult(writeLines(unboxString(args[0]), _hostStrings(args[1])));
}

function _stdFsCopyFile(slots: HostSlots, args: RaiserValue[]): RaiserValue {
	return _vmVoidResult(copyFile(_readForBuild(slots, unboxString(args[0])), unboxString(args[1])));
}

function _stdFsCopyFileExclusive(slots: HostSlots, args: RaiserValue[]): RaiserValue {
	return _vmVoidResult(copyFileExclusive(_readForBuild(slots, unboxString(args[0])), unboxString(args[1])));
}

function _stdFsWriteFileExclusive(args: RaiserValue[]): RaiserValue {
	return _vmVoidResult(writeFileExclusive(unboxString(args[0]), unboxString(args[1])));
}

function _stdFsChmod(args: RaiserValue[]): RaiserValue {
	return _vmVoidResult(chmod(unboxString(args[0]), unboxInt(args[1]) as int32));
}

function _stdFsMkdir(args: RaiserValue[]): RaiserValue {
	return _vmVoidResult(mkdir(unboxString(args[0])));
}

function _stdFsMkdirExclusive(args: RaiserValue[]): RaiserValue {
	return _vmVoidResult(mkdirExclusive(unboxString(args[0])));
}

function _stdFsEnsureDir(args: RaiserValue[]): RaiserValue {
	return _vmVoidResult(ensureDir(unboxString(args[0])));
}

function _stdFsRmdir(args: RaiserValue[]): RaiserValue {
	return _vmVoidResult(rmdir(unboxString(args[0])));
}

function _stdFsRemove(args: RaiserValue[]): RaiserValue {
	return _vmVoidResult(remove(unboxString(args[0])));
}

function _stdFsRemoveAll(args: RaiserValue[]): RaiserValue {
	return _vmVoidResult(removeAll(unboxString(args[0])));
}

function _stdFsRename(args: RaiserValue[]): RaiserValue {
	return _vmVoidResult(rename(unboxString(args[0]), unboxString(args[1])));
}

function _stdFsSymlink(args: RaiserValue[]): RaiserValue {
	return _vmVoidResult(symlink(unboxString(args[0]), unboxString(args[1])));
}

function _stdFsExists(args: RaiserValue[]): RaiserValue {
	return boxBool(exists(unboxString(args[0])));
}

function _stdFsIsFile(args: RaiserValue[]): RaiserValue {
	return boxBool(isFile(unboxString(args[0])));
}

function _stdFsIsDir(args: RaiserValue[]): RaiserValue {
	return boxBool(isDir(unboxString(args[0])));
}

function _stdFsIsExecutable(args: RaiserValue[]): RaiserValue {
	return boxBool(isExecutable(unboxString(args[0])));
}

function _stdFsRealpath(args: RaiserValue[]): RaiserValue {
	return boxString(realpath(unboxString(args[0])));
}

function _stdFsFileSize(args: RaiserValue[]): RaiserValue {
	return boxInt(fileSize(unboxString(args[0])));
}

function _stdFsModifiedTime(args: RaiserValue[]): RaiserValue {
	return boxInt(modifiedTime(unboxString(args[0])));
}

function _stdFsChangedTime(args: RaiserValue[]): RaiserValue {
	return boxInt(changedTime(unboxString(args[0])));
}

function _stdFsChangeStamp(args: RaiserValue[]): RaiserValue {
	return boxString(changeStamp(unboxString(args[0])));
}

function _vmExecFileResult(r: ExecFileResult): RaiserValue {
	return _toVm(hostObject(
		["started", "pipeOk", "exitCode", "signal", "output", "errorOutput", "startErrno"],
		[
			hostValue(boxBool(r.started)), hostValue(boxBool(r.pipeOk)), hostValue(boxInt(r.exitCode as number)), hostValue(boxInt(r.signal)),
			hostString(r.output), hostString(r.errorOutput), hostValue(boxInt(r.startErrno)),
		],
	));
}

function _stdProcessCaptureShell(slots: HostSlots, args: RaiserValue[]): RaiserValue {
	return _vmExecFileResult(compileTimeCapture(slots, "captureShell", [unboxString(args[0])]));
}

function _stdProcessCaptureArgv(slots: HostSlots, args: RaiserValue[]): RaiserValue {
	return _vmExecFileResult(compileTimeCapture(slots, "captureArgv", [unboxString(args[0]), unboxString(args[2]), ..._unboxStringArrayArg(args[1])]));
}

function _stdProcessRunInherited(slots: HostSlots, args: RaiserValue[]): RaiserValue {
	registerCompileTimeProcess(slots);
	return boxFloat(runInherited(unboxString(args[0]), _unboxStringArrayArg(args[1])));
}

function _stdProcessSpawnUnsupported(args: RaiserValue[]): RaiserValue {
	return boxBool(spawnUnsupported(unboxInt(args[0]) as int32));
}

function _stdProcessSetEnv(args: RaiserValue[]): RaiserValue {
	return boxBool(machineEnv.set(unboxString(args[0]), unboxString(args[1])));
}

function _stdProcessUnsetEnv(args: RaiserValue[]): RaiserValue {
	return boxBool(machineEnv.delete(unboxString(args[0])));
}

function _stdProcessExecFileResult(slots: HostSlots, args: RaiserValue[]): RaiserValue {
	return _vmExecFileResult(compileTimeCapture(slots, "execFileResult", [unboxString(args[0]), args.length > 2 ? unboxString(args[2]) : "", ...(args.length > 1 ? _unboxStringArrayArg(args[1]) : [])]));
}

// --- Network ---

function _hostFetchOptions(v: RaiserValue): FetchOptions | null {
	if (v.kind == RaiserValueKind.Nil) return null;
	const options = _hostValueOf(v);
	const headers = options.field("headers");
	return {
		method: options.field("method").text(),
		body: options.field("body").text(),
		headers: headers.root.kind == RaiserValueKind.Nil ? null : { _names: _hostTexts(headers.field("_names")), _values: _hostTexts(headers.field("_values")) },
		timeout: unboxInt(options.field("timeout").root) as int32,
		maxRedirects: unboxInt(options.field("maxRedirects").root) as int32,
	};
}

function _fetchReplied(r: Result<HttpResponse, HttpError>): RaiserHostValue {
	if (!r.ok) {
		const error = hostObject(["kind", "message"], [hostValue(boxInt(r.error.kind as number)), hostString(r.error.message)]);
		return hostObject(["ok", "error"], [hostValue(boxBool(false)), error]);
	}
	const response = r.value;
	const headers = hostObject(["_names", "_values"], [_vmStrings(response.headers._names), _vmStrings(response.headers._values)]);
	return _vmSuccess(hostObject(
		["status", "statusText", "headers", "rawBody"],
		[hostValue(boxInt(response.status)), hostString(response.statusText), headers, hostString(rawString(response.bytes))],
	));
}

async function _settleFetch(promise: HostPromise, url: string, options: FetchOptions | null): Promise<void> {
	resolveHostPromise(promise, _fetchReplied(await fetch(url, options)));
}

// The guest's `fetch`: a promise the C fetch settles on a later turn of the host's loop.
export function stdFetchRequest(args: RaiserValue[]): RaiserValue {
	const promise = hostPromise();
	asyncCheck(_settleFetch(promise, unboxString(args[0]), _hostFetchOptions(args[1])));
	return hostPromiseValue(promise);
}

export function stdFetchRequestSync(args: RaiserValue[]): RaiserValue {
	return _toVm(_fetchReplied(fetchSync(unboxString(args[0]), _hostFetchOptions(args[1]))));
}

// --- WebSocket ---
// One routine per operation of the C client, over the host's own connection. A guest names the connection by the
// number the host gave it, never by its descriptor, which the OS reuses once the connection closes.

const _wsLinks: Map<int32, WsClient> = new Map<int32, WsClient>();
let _wsNextLink: int32 = 1;

function _wsOptions(v: RaiserValue): ConnectOptions | null {
	if (v.kind == RaiserValueKind.Nil) return null;
	const options = _hostValueOf(v);
	return {
		subprotocols: _hostTexts(options.field("subprotocols")),
		extraHeaders: _hostTexts(options.field("extraHeaders")),
		recvSendTimeoutMs: unboxInt(options.field("recvSendTimeoutMs").root) as int32,
	};
}

function _wsLinked(r: Result<WsClient, WsError>): RaiserHostValue {
	const names = ["ok", "errorKind", "errorMessage", "link", "fd", "subprotocol"];
	if (!r.ok) {
		return hostObject(names, [
			hostValue(boxBool(false)), hostValue(boxInt(r.error.kind as number)), hostString(r.error.message),
			hostValue(boxInt(0)), hostValue(boxInt(-1)), hostString(""),
		]);
	}
	const link = _wsNextLink;
	_wsNextLink += 1;
	_wsLinks.set(link, r.value);
	return hostObject(names, [
		hostValue(boxBool(true)), hostValue(boxInt(0)), hostString(""),
		hostValue(boxInt(link)), hostValue(boxInt(r.value.fd)), hostString(r.value.subprotocol),
	]);
}

// A closed connection's number is forgotten; an operation on it answers as the C client answers on a closed one.
function _wsStateAfter(link: int32, ws: WsClient): WsState {
	if (ws.state == WsState.Closed) _wsLinks.delete(link);
	return ws.state;
}

function _wsReplied(state: WsState, r: Result<void, WsError>): RaiserHostValue {
	const names = ["state", "ok", "errorKind", "errorMessage"];
	const head = hostValue(boxInt(state as number));
	if (r.ok) return hostObject(names, [head, hostValue(boxBool(true)), hostValue(boxInt(0)), hostString("")]);
	return hostObject(names, [head, hostValue(boxBool(false)), hostValue(boxInt(r.error.kind as number)), hostString(r.error.message)]);
}

function _wsReceived(state: WsState, r: Result<WsMessage, WsError>): RaiserHostValue {
	const names = ["state", "ok", "errorKind", "errorMessage", "kind", "data", "closeCode"];
	const head = hostValue(boxInt(state as number));
	if (!r.ok) {
		return hostObject(names, [
			head, hostValue(boxBool(false)), hostValue(boxInt(r.error.kind as number)), hostString(r.error.message),
			hostValue(boxInt(0)), hostString(""), hostValue(boxInt(0)),
		]);
	}
	return hostObject(names, [
		head, hostValue(boxBool(true)), hostValue(boxInt(0)), hostString(""),
		hostValue(boxInt(r.value.kind as number)), hostString(wsBytesToString(r.value.data)), hostValue(boxInt(r.value.closeCode)),
	]);
}

function _wsLinkOf(v: RaiserValue): int32 {
	return unboxInt(v) as int32;
}

function _wsGoneReplied(operation: string): RaiserHostValue {
	return _wsReplied(WsState.Closed, operation == "close" ? Result.ok(null) : Result.err(wsClosed(`${operation} on Closed connection`)));
}

function _wsGoneReceived(): RaiserHostValue {
	return _wsReceived(WsState.Closed, Result.err(wsClosed("recv on Closed connection")));
}

async function _wsSettleConnect(promise: HostPromise, url: string, options: ConnectOptions | null): Promise<void> {
	resolveHostPromise(promise, _wsLinked(await wsConnect(url, options)));
}

async function _wsSettleSend(promise: HostPromise, link: int32, ws: WsClient, binary: boolean, payload: string): Promise<void> {
	const sent = binary ? await ws.wsSendBinary(wsStringToBytes(payload)) : await ws.wsSendText(payload);
	resolveHostPromise(promise, _wsReplied(_wsStateAfter(link, ws), sent));
}

async function _wsSettleRecv(promise: HostPromise, link: int32, ws: WsClient): Promise<void> {
	const message = await ws.wsRecv();
	resolveHostPromise(promise, _wsReceived(_wsStateAfter(link, ws), message));
}

async function _wsSettleClose(promise: HostPromise, link: int32, ws: WsClient, code: int32, reason: string): Promise<void> {
	const closed = await ws.wsClose(code, reason);
	resolveHostPromise(promise, _wsReplied(_wsStateAfter(link, ws), closed));
}

function _stdWsConnect(args: RaiserValue[]): RaiserValue {
	const promise = hostPromise();
	asyncCheck(_wsSettleConnect(promise, unboxString(args[0]), _wsOptions(args[1])));
	return hostPromiseValue(promise);
}

function _stdWsConnectSync(args: RaiserValue[]): RaiserValue {
	return _toVm(_wsLinked(wsConnectSync(unboxString(args[0]), _wsOptions(args[1]))));
}

function _stdWsSend(args: RaiserValue[]): RaiserValue {
	const promise = hostPromise();
	const link = _wsLinkOf(args[0]);
	if (!_wsLinks.has(link)) resolveHostPromise(promise, _wsGoneReplied("send"));
	else asyncCheck(_wsSettleSend(promise, link, _wsLinks.get(link)!, unboxBool(args[1]), unboxString(args[2])));
	return hostPromiseValue(promise);
}

function _stdWsSendSync(args: RaiserValue[]): RaiserValue {
	const link = _wsLinkOf(args[0]);
	if (!_wsLinks.has(link)) return _toVm(_wsGoneReplied("send"));
	const ws = _wsLinks.get(link)!;
	const payload = unboxString(args[2]);
	const sent = unboxBool(args[1]) ? ws.wsSendBinarySync(wsStringToBytes(payload)) : ws.wsSendTextSync(payload);
	return _toVm(_wsReplied(_wsStateAfter(link, ws), sent));
}

function _stdWsRecv(args: RaiserValue[]): RaiserValue {
	const promise = hostPromise();
	const link = _wsLinkOf(args[0]);
	if (!_wsLinks.has(link)) resolveHostPromise(promise, _wsGoneReceived());
	else asyncCheck(_wsSettleRecv(promise, link, _wsLinks.get(link)!));
	return hostPromiseValue(promise);
}

function _stdWsRecvSync(args: RaiserValue[]): RaiserValue {
	const link = _wsLinkOf(args[0]);
	if (!_wsLinks.has(link)) return _toVm(_wsGoneReceived());
	const ws = _wsLinks.get(link)!;
	return _toVm(_wsReceived(_wsStateAfter(link, ws), ws.wsRecvSync()));
}

function _stdWsClose(args: RaiserValue[]): RaiserValue {
	const promise = hostPromise();
	const link = _wsLinkOf(args[0]);
	if (!_wsLinks.has(link)) resolveHostPromise(promise, _wsGoneReplied("close"));
	else asyncCheck(_wsSettleClose(promise, link, _wsLinks.get(link)!, unboxInt(args[1]) as int32, unboxString(args[2])));
	return hostPromiseValue(promise);
}

function _stdWsCloseSync(args: RaiserValue[]): RaiserValue {
	const link = _wsLinkOf(args[0]);
	if (!_wsLinks.has(link)) return _toVm(_wsGoneReplied("close"));
	const ws = _wsLinks.get(link)!;
	return _toVm(_wsReplied(_wsStateAfter(link, ws), ws.wsCloseSync(unboxInt(args[1]) as int32, unboxString(args[2]))));
}

// The network a host gives its guests: `msc run` registers it for every program, an embedder per interpreter
// (`implementRoutine(interp, name, routine)`).
export function eachNetworkRoutine(give: (name: string, routine: RaiserHostFn) => void): void {
	give("std/core/fetch.request", stdFetchRequest);
	give("std/core/fetch.requestSync", stdFetchRequestSync);
	give("std/core/websocket.connect", _stdWsConnect);
	give("std/core/websocket.connectSync", _stdWsConnectSync);
	give("std/core/websocket.send", _stdWsSend);
	give("std/core/websocket.sendSync", _stdWsSendSync);
	give("std/core/websocket.recv", _stdWsRecv);
	give("std/core/websocket.recvSync", _stdWsRecvSync);
	give("std/core/websocket.close", _stdWsClose);
	give("std/core/websocket.closeSync", _stdWsCloseSync);
}

// Not a runtime host: a build's macros and an embedder's guests reach the network only through a host that registers it, as `msc run` does.
export function registerNetworkHosts(): void {
	eachNetworkRoutine((name: string, routine: RaiserHostFn): void => { registerHostFn(name, routine); });
}

// --- File system bridges ---

function _bridgeMsFsExists(args: RaiserValue[]): RaiserValue {
	return boxInt(exists(unboxString(args[0])) ? 1 : 0);
}

function _bridgeMsFsRealPath(args: RaiserValue[]): RaiserValue {
	return boxString(realpath(unboxString(args[0])));
}

function _bridgeMsFsIsFile(args: RaiserValue[]): RaiserValue {
	return boxInt(isFile(unboxString(args[0])) ? 1 : 0);
}

function _bridgeMsFsIsDir(args: RaiserValue[]): RaiserValue {
	return boxInt(isDir(unboxString(args[0])) ? 1 : 0);
}

function _bridgeMsFsIsExecutable(args: RaiserValue[]): RaiserValue {
	return boxInt(isExecutable(unboxString(args[0])) ? 1 : 0);
}

function _bridgeMsFsFileSize(args: RaiserValue[]): RaiserValue {
	return boxInt(fileSize(unboxString(args[0])));
}

function _bridgeMsFsModifiedTime(args: RaiserValue[]): RaiserValue {
	return boxInt(modifiedTime(unboxString(args[0])));
}

function _bridgeMsFsChangedTime(args: RaiserValue[]): RaiserValue {
	return boxInt(changedTime(unboxString(args[0])));
}

function _bridgeMsFsChmod(slots: HostSlots, args: RaiserValue[]): RaiserValue {
	const r = chmod(unboxString(args[0]), unboxInt(args[1]) as int32);
	return _fsResultToInt(slots, r.ok, r.ok ? IoErrorKind.NotFound : r.error.kind);
}

function _bridgeMsFsChangeStamp(args: RaiserValue[]): RaiserValue {
	return boxString(changeStamp(unboxString(args[0])));
}

function _bridgeMsFsReadFile(slots: HostSlots, args: RaiserValue[]): RaiserValue {
	const path = unboxString(args[0]);
	const r = readFileBytes(path);
	registerCompileTimeRead(slots, resolve(path, cwd()));
	if (r.ok) {
		slots.lastFsErrno = 0;
		return _vmBytesText(r.value);
	}
	_setFsErrno(slots, r.error.kind);
	return boxString("");
}

function _bridgeMsFsLastErrno(slots: HostSlots, args: RaiserValue[]): RaiserValue {
	return boxInt(slots.lastFsErrno);
}

function _bridgeMsFsWriteFileMode(slots: HostSlots, args: RaiserValue[]): RaiserValue {
	// args[2] = the fopen mode the C native would use ("wb" overwrite,
	// "ab" append — std/fs writeFile/appendFile pass exactly those). Honor it:
	// ignoring the mode made appendFile silently TRUNCATE inside the VM.
	const path = unboxString(args[0]);
	const content = unboxString(args[1]);
	const mode = args.length > 2 ? unboxString(args[2]) : "wb";
	const r = mode.startsWith("a")
		? appendFile(path, content)
		: mode.endsWith("x") ? writeFileExclusive(path, content) : writeFile(path, content);
	return _fsResultToInt(slots, r.ok, r.ok ? IoErrorKind.NotFound : r.error.kind);
}

function _bridgeMsFsCopyFile(slots: HostSlots, args: RaiserValue[]): RaiserValue {
	const src = unboxString(args[0]);
	const r = copyFile(src, unboxString(args[1]));
	registerCompileTimeRead(slots, resolve(src, cwd()));
	return _fsResultToInt(slots, r.ok, r.ok ? IoErrorKind.NotFound : r.error.kind);
}

function _bridgeMsFsCopyFileExclusive(slots: HostSlots, args: RaiserValue[]): RaiserValue {
	const src = unboxString(args[0]);
	const r = copyFileExclusive(src, unboxString(args[1]));
	registerCompileTimeRead(slots, resolve(src, cwd()));
	return _fsResultToInt(slots, r.ok, r.ok ? IoErrorKind.NotFound : r.error.kind);
}

function _bridgeMsFsMkdir(slots: HostSlots, args: RaiserValue[]): RaiserValue {
	const r = mkdir(unboxString(args[0]));
	return _fsResultToInt(slots, r.ok, r.ok ? IoErrorKind.NotFound : r.error.kind);
}

function _bridgeMsFsMkdirExclusive(slots: HostSlots, args: RaiserValue[]): RaiserValue {
	const r = mkdirExclusive(unboxString(args[0]));
	return _fsResultToInt(slots, r.ok, r.ok ? IoErrorKind.NotFound : r.error.kind);
}

function _bridgeMsFsRmdir(slots: HostSlots, args: RaiserValue[]): RaiserValue {
	const r = rmdir(unboxString(args[0]));
	return _fsResultToInt(slots, r.ok, r.ok ? IoErrorKind.NotFound : r.error.kind);
}

function _bridgeMsFsRemove(slots: HostSlots, args: RaiserValue[]): RaiserValue {
	const r = remove(unboxString(args[0]));
	return _fsResultToInt(slots, r.ok, r.ok ? IoErrorKind.NotFound : r.error.kind);
}

function _bridgeMsFsRename(slots: HostSlots, args: RaiserValue[]): RaiserValue {
	const r = rename(unboxString(args[0]), unboxString(args[1]));
	return _fsResultToInt(slots, r.ok, r.ok ? IoErrorKind.NotFound : r.error.kind);
}

function _bridgeMsFsSymlink(slots: HostSlots, args: RaiserValue[]): RaiserValue {
	const r = symlink(unboxString(args[0]), unboxString(args[1]));
	return _fsResultToInt(slots, r.ok, r.ok ? IoErrorKind.NotFound : r.error.kind);
}

function _bridgeMsFsReadDirEntries(slots: HostSlots, args: RaiserValue[]): RaiserValue {
	// C contract: returns lines separated by "\n", empty on error
	// (caller polls errno). MS readDir returns string[]; join with "\n".
	// readDir returns [] silently on failure — pre-check via
	// exists+isDir so callers polling errno see a non-zero value when path
	// is missing or not a directory.
	const path = unboxString(args[0]);
	if (!exists(path) || !isDir(path)) {
		_setFsErrno(slots, IoErrorKind.NotFound);
		return boxString("");
	}
	slots.lastFsErrno = 0;
	const entries = readDir(path);
	return boxString(entries.join("\n"));
}

// --- Process bridges ---

function _bridgeMsProcessCwd(args: RaiserValue[]): RaiserValue {
	return boxString(cwd());
}

function _bridgeMsProcessPlatform(args: RaiserValue[]): RaiserValue {
	return boxString(platform);
}

function _bridgeMsProcessArch(args: RaiserValue[]): RaiserValue {
	return boxString(arch);
}

function _bridgeMsProcessExecPath(args: RaiserValue[]): RaiserValue {
	return boxString(execPath());
}

function _bridgeMsProcessPid(args: RaiserValue[]): RaiserValue {
	return boxInt(ownPid);
}

function _bridgeMsProcessGetEnv(slots: HostSlots, args: RaiserValue[]): RaiserValue {
	const name = unboxString(args[0]);
	registerCompileTimeEnv(slots, name);
	return boxString(env.get(name));
}

// Spawn-result state machine. The MS wrapper calls msProcessSpawnSync(cmd)
// to run the child, then polls these getters individually for status.


function _bridgeMsProcessSpawnSync(slots: HostSlots, args: RaiserValue[]): RaiserValue {
	const r = compileTimeCapture(slots, "exec", [unboxString(args[0])]);
	slots.spawnStdout = r.output;
	slots.spawnStderr = r.errorOutput;
	slots.spawnExitCode = r.exitCode as number;
	slots.spawnSignal = r.signal;
	slots.spawnOk = r.started ? 1 : 0;
	slots.spawnPipeOk = r.pipeOk ? 1 : 0;
	return boxString(slots.spawnStdout);
}

function _bridgeMsProcSpawnGetOk(slots: HostSlots, args: RaiserValue[]): RaiserValue {
	return boxInt(slots.spawnOk);
}

function _bridgeMsProcSpawnGetPipeOk(slots: HostSlots, args: RaiserValue[]): RaiserValue {
	return boxInt(slots.spawnPipeOk);
}

function _bridgeMsProcSpawnGetErrno(slots: HostSlots, args: RaiserValue[]): RaiserValue {
	return boxInt(slots.spawnErrno);
}

function _bridgeMsProcSpawnGetUnsupported(slots: HostSlots, args: RaiserValue[]): RaiserValue {
	return boxInt(spawnUnsupported(slots.spawnErrno as int32) ? 1 : 0);
}

function _bridgeMsProcSpawnGetExitCode(slots: HostSlots, args: RaiserValue[]): RaiserValue {
	return boxInt(slots.spawnExitCode);
}

function _bridgeMsProcSpawnGetSignal(slots: HostSlots, args: RaiserValue[]): RaiserValue {
	return boxInt(slots.spawnSignal);
}

function _bridgeMsProcSpawnGetStderr(slots: HostSlots, args: RaiserValue[]): RaiserValue {
	return boxString(slots.spawnStderr);
}

// --- Process bridges (envvars get/exists/put/del all registered; execCmdEx
// registered behind the danger flag; quit is deliberately NOT an op — exit is
// handled at the codegen tier, see the Halt intercept) ---

function _bridgeMsProcessArgv(args: RaiserValue[]): RaiserValue {
	const heapOrNull = activeHostArrayHeap();
	if (heapOrNull == null) return raiserNil();
	const heap: RaiserArrayHeap = heapOrNull;
	const h = heapAllocArray(heap);
	const program = activeProgramArgv();
	if (program != null) {
		for (const a of program) {
			heapArrayPush(heap, h, heapAllocStoredString(heap, a));
		}
	} else {
		for (const a of argv) {
			heapArrayPush(heap, h, heapAllocStoredString(heap, a));
		}
	}
	return raiserArray(h);
}

function _bridgeMsProcessSelfCommand(args: RaiserValue[]): RaiserValue {
	const heapOrNull = activeHostArrayHeap();
	if (heapOrNull == null) return raiserNil();
	const heap: RaiserArrayHeap = heapOrNull;
	const command = activeSelfCommand();
	if (command == null) {
		raiseFromHost("selfCommand has no program to start again: only a program run by `msc run` or `msc x` has one", true);
		return raiserNil();
	}
	const h = heapAllocArray(heap);
	for (const part of command) heapArrayPush(heap, h, heapAllocStoredString(heap, part));
	return raiserArray(h);
}

function _bridgeMsProcessSetEnv(args: RaiserValue[]): RaiserValue {
	return boxInt(machineEnv.set(unboxString(args[0]), unboxString(args[1])) ? 1 : 0);
}

function _bridgeMsProcessUnsetEnv(args: RaiserValue[]): RaiserValue {
	return boxInt(machineEnv.delete(unboxString(args[0])) ? 1 : 0);
}

function _bridgeMsProcessEnvAt(slots: HostSlots, args: RaiserValue[]): RaiserValue {
	registerCompileTimeProcess(slots);
	const variables = envPairs();
	const names = variables.keys().toArray();
	const index = unboxInt(args[0]);
	return boxString(index < names.length ? `${names[index]}=${variables.get(names[index]) ?? ""}` : "");
}

function _unboxStringArrayArg(v: RaiserValue): string[] {
	const out: string[] = [];
	if (v.kind != RaiserValueKind.Array) return out;
	const heapOrNull = activeHostArrayHeap();
	if (heapOrNull == null) return out;
	const heap: RaiserArrayHeap = heapOrNull;
	const n = heapArrayLen(heap, v.intVal);
	let i = 0;
	while (i < n) {
		out.push(unboxString(heapArrayGet(heap, v.intVal, i)));
		i = i + 1;
	}
	return out;
}

function _bridgeMsProcessExecFile(slots: HostSlots, args: RaiserValue[]): RaiserValue {
	registerCompileTimeProcess(slots);
	const r = execFile(unboxString(args[0]), _unboxStringArrayArg(args[1]));
	return boxInt(r);
}

function _bridgeMsProcessSpawnSyncArgv(slots: HostSlots, args: RaiserValue[]): RaiserValue {
	const r = compileTimeCapture(slots, "execFileResult", [unboxString(args[0]), unboxString(args[2]), ..._unboxStringArrayArg(args[1])]);
	slots.spawnStdout = r.output;
	slots.spawnStderr = r.errorOutput;
	slots.spawnExitCode = r.exitCode as number;
	slots.spawnSignal = r.signal;
	slots.spawnOk = r.started ? 1 : 0;
	slots.spawnPipeOk = r.pipeOk ? 1 : 0;
	slots.spawnErrno = r.startErrno;
	return boxString(slots.spawnStdout);
}


// --- std/process/child bridges ---
// The VM sees an index into slots.children, never the ChildCore, so a forged or
// stale handle is refused instead of dereferenced. closeHostChildren kills and
// reaps whatever the program left open when its run ends.


function _childOf(slots: HostSlots, v: RaiserValue): ChildCore | null {
	const id = unboxInt(v) as int64;
	const child = id >= 1 && id <= slots.children.length ? slots.children[id - 1] : null;
	if (child == null) raiseFromHost(`ChildProcess handle ${id} is not a live child of this run`, true);
	return child;
}

export function closeHostChildren(routines: HostRoutines | null): void {
	if (routines == null) return;
	const slots = routines!.slots;
	for (const child of slots.children) {
		if (child != null) child.close();
	}
	slots.children.length = 0;
}

function _trackHostChild(slots: HostSlots, started: Result<ChildCore, int32>): RaiserValue {
	if (!started.ok) return raiserInt(-(started.error as int64));
	slots.children.push(started.value);
	return raiserInt(slots.children.length as int64);
}

function _bridgeMsProcChildSpawn(slots: HostSlots, args: RaiserValue[]): RaiserValue {
	registerCompileTimeProcess(slots);
	return _trackHostChild(slots, spawnChild(
		unboxString(args[0]), _unboxStringArrayArg(args[1]),
		unboxString(args[2]), unboxInt(args[3]) as int32, null,
	));
}

function _bridgeMsProcChildSpawnEnv(slots: HostSlots, args: RaiserValue[]): RaiserValue {
	registerCompileTimeProcess(slots);
	return _trackHostChild(slots, spawnChild(
		unboxString(args[0]), _unboxStringArrayArg(args[1]),
		unboxString(args[2]), unboxInt(args[3]) as int32,
		_unboxStringArrayArg(args[4]),
	));
}

function _bridgeMsProcChildIsUnsupported(args: RaiserValue[]): RaiserValue {
	return boxInt(spawnUnsupported(-(unboxInt(args[0]) as int32)) ? 1 : 0);
}

function _bridgeMsProcChildPid(slots: HostSlots, args: RaiserValue[]): RaiserValue {
	const c = _childOf(slots, args[0]);
	return c == null ? raiserNil() : boxInt(c.pid);
}

function _bridgeMsProcChildErrno(slots: HostSlots, args: RaiserValue[]): RaiserValue {
	const c = _childOf(slots, args[0]);
	return c == null ? raiserNil() : boxInt(c.lastErrno);
}

function _bridgeMsProcChildWritten(slots: HostSlots, args: RaiserValue[]): RaiserValue {
	const c = _childOf(slots, args[0]);
	return c == null ? raiserNil() : raiserInt(c.written);
}

function _bridgeMsProcChildWrite(slots: HostSlots, args: RaiserValue[]): RaiserValue {
	const c = _childOf(slots, args[0]);
	return c == null ? raiserNil() : boxInt(c.write(unboxString(args[1]), unboxInt(args[2]) as int64));
}

function _bridgeMsProcChildCloseStdin(slots: HostSlots, args: RaiserValue[]): RaiserValue {
	const c = _childOf(slots, args[0]);
	if (c != null) c.closeStdin();
	return raiserNil();
}

function _bridgeMsProcChildRead(slots: HostSlots, args: RaiserValue[]): RaiserValue {
	const c = _childOf(slots, args[0]);
	return c == null ? raiserNil() : boxInt(c.read(unboxInt(args[1]) as int32, unboxInt(args[2]) as int64));
}

function _bridgeMsProcChildTake(slots: HostSlots, args: RaiserValue[]): RaiserValue {
	const c = _childOf(slots, args[0]);
	return c == null ? raiserNil() : boxString(c.take(unboxInt(args[1]) as int32));
}

function _bridgeMsProcChildWait(slots: HostSlots, args: RaiserValue[]): RaiserValue {
	const c = _childOf(slots, args[0]);
	return c == null ? raiserNil() : boxInt(c.wait(unboxInt(args[1]) as int64));
}

function _bridgeMsProcChildKill(slots: HostSlots, args: RaiserValue[]): RaiserValue {
	const c = _childOf(slots, args[0]);
	return c == null ? raiserNil() : boxInt(c.kill());
}

function _bridgeMsProcChildExitCode(slots: HostSlots, args: RaiserValue[]): RaiserValue {
	const c = _childOf(slots, args[0]);
	return c == null ? raiserNil() : boxInt(c.exitCode() as number);
}

function _bridgeMsProcChildSignal(slots: HostSlots, args: RaiserValue[]): RaiserValue {
	const c = _childOf(slots, args[0]);
	return c == null ? raiserNil() : boxInt(c.signal());
}

function _bridgeMsProcChildPeakRss(slots: HostSlots, args: RaiserValue[]): RaiserValue {
	const c = _childOf(slots, args[0]);
	return c == null ? raiserNil() : boxInt(c.peakRss() as number);
}

function _bridgeMsProcChildClose(slots: HostSlots, args: RaiserValue[]): RaiserValue {
	const c = _childOf(slots, args[0]);
	if (c != null) c.close();
	return raiserNil();
}

function _bridgeMsProcChildFree(slots: HostSlots, args: RaiserValue[]): RaiserValue {
	const c = _childOf(slots, args[0]);
	if (c != null) {
		c.close();
		slots.children[(unboxInt(args[0]) as int64) - 1] = null;
	}
	return raiserNil();
}

// --- std/io bridges (standard streams) ---
// Same static-inline shims the C tier links from runtime/io/streams.h,
// reached through msc's own std/io import — writeStdout/Stderr flush
// immediately (LSP framing), readLine strips \n or \r\n.

function _bridgeMsReadLine(args: RaiserValue[]): RaiserValue {
	return boxString(readLine());
}

function _bridgeMsReadBytes(vm: RaiserVM): void {
	const bytes = readBytes(hostArgFloat(vm, 0));
	hostReturn(vm, raiserArray(heapAllocBytesOf(vm.arrayHeap, bufferData(bytes) as int64, bytes.length as int64)));
}

function _bridgeMsStdinHasData(args: RaiserValue[]): RaiserValue {
	return boxInt(stdinHasData() ? 1 : 0);
}

function _bridgeMsWriteStdout(args: RaiserValue[]): RaiserValue {
	writeStdout(unboxString(args[0]));
	return raiserNil();
}

function _bridgeMsWriteStderr(args: RaiserValue[]): RaiserValue {
	writeStderr(unboxString(args[0]));
	return raiserNil();
}

function _bridgeMsEprintln(args: RaiserValue[]): RaiserValue {
	writeStderr(unboxString(args[0]) + "\n");
	return raiserNil();
}

function _bridgeMsStdinDisableBuffering(slots: HostSlots, args: RaiserValue[]): RaiserValue {
	stdinDisableBuffering();
	return raiserNil();
}

// --- std/compress/zip bridges ---
// The VM sees an index into slots.zipReaders or slots.zipWriters, never the object; 0 is
// the handle a closed or failed open leaves, and answers as no archive does.


function _zipReaderOf(slots: HostSlots, v: RaiserValue): ZipReader | null {
	const id = unboxInt(v) as int64;
	if (id == 0) return null;
	const reader = id >= 1 && id <= slots.zipReaders.length ? slots.zipReaders[id - 1] : null;
	if (reader == null) raiseFromHost(`zip reader handle ${id} is not an open archive of this run`, true);
	return reader;
}

function _zipWriterOf(slots: HostSlots, v: RaiserValue): ZipWriter | null {
	const id = unboxInt(v) as int64;
	if (id == 0) return null;
	const writer = id >= 1 && id <= slots.zipWriters.length ? slots.zipWriters[id - 1] : null;
	if (writer == null) raiseFromHost(`zip writer handle ${id} is not an open writer of this run`, true);
	return writer;
}

function _bridgeMsZipReaderOpen(slots: HostSlots, args: RaiserValue[]): RaiserValue {
	const reader = new ZipReader();
	if (!reader.start(unboxString(args[0]).asBytes())) return raiserInt(0);
	slots.zipReaders.push(reader);
	return raiserInt(slots.zipReaders.length as int64);
}

function _bridgeMsZipReaderCount(slots: HostSlots, args: RaiserValue[]): RaiserValue {
	const reader = _zipReaderOf(slots, args[0]);
	return boxInt(reader != null ? reader.count() : -1);
}

function _bridgeMsZipReaderEntryName(slots: HostSlots, args: RaiserValue[]): RaiserValue {
	const reader = _zipReaderOf(slots, args[0]);
	return boxString(reader != null ? reader.entryName(unboxInt(args[1]) as int32) : "");
}

function _bridgeMsZipReaderEntrySize(slots: HostSlots, args: RaiserValue[]): RaiserValue {
	const reader = _zipReaderOf(slots, args[0]);
	return raiserInt(reader != null ? reader.entrySize(unboxInt(args[1]) as int32) : -1);
}

function _bridgeMsZipReaderEntryIsDir(slots: HostSlots, args: RaiserValue[]): RaiserValue {
	const reader = _zipReaderOf(slots, args[0]);
	return boxInt(reader != null ? reader.entryIsDir(unboxInt(args[1]) as int32) : -1);
}

function _bridgeMsZipReaderFind(slots: HostSlots, args: RaiserValue[]): RaiserValue {
	const reader = _zipReaderOf(slots, args[0]);
	return boxInt(reader != null ? reader.find(unboxString(args[1])) : -1);
}

function _bridgeMsZipReaderExtract(slots: HostSlots, args: RaiserValue[]): RaiserValue {
	const reader = _zipReaderOf(slots, args[0]);
	const data = reader != null ? reader.extract(unboxInt(args[1]) as int32) : null;
	return boxString(data != null ? rawString(data) : "");
}

function _bridgeMsZipReaderClose(slots: HostSlots, args: RaiserValue[]): RaiserValue {
	const reader = _zipReaderOf(slots, args[0]);
	if (reader != null) {
		reader.close();
		slots.zipReaders[(unboxInt(args[0]) as int64) - 1] = null;
	}
	return raiserNil();
}

function _bridgeMsZipWriterNew(slots: HostSlots, args: RaiserValue[]): RaiserValue {
	const writer = new ZipWriter();
	if (!writer.isOpen()) return raiserInt(0);
	slots.zipWriters.push(writer);
	return raiserInt(slots.zipWriters.length as int64);
}

function _bridgeMsZipWriterAdd(slots: HostSlots, args: RaiserValue[]): RaiserValue {
	const writer = _zipWriterOf(slots, args[0]);
	const added = writer != null && writer.add(unboxString(args[1]), unboxString(args[2]).asBytes(), unboxInt(args[3]) as int32);
	return boxInt(added ? 0 : -1);
}

function _bridgeMsZipWriterFinalize(slots: HostSlots, args: RaiserValue[]): RaiserValue {
	const writer = _zipWriterOf(slots, args[0]);
	const data = writer != null ? writer.finalize() : null;
	return boxString(data != null ? rawString(data) : "");
}

function _bridgeMsZipWriterClose(slots: HostSlots, args: RaiserValue[]): RaiserValue {
	const writer = _zipWriterOf(slots, args[0]);
	if (writer != null) {
		writer.close();
		slots.zipWriters[(unboxInt(args[0]) as int64) - 1] = null;
	}
	return raiserNil();
}

// --- std/crypto bridges (hash family) ---

function _bridgeMsCryptoInit(args: RaiserValue[]): RaiserValue {
	return boxBool(cryptoInit());
}

function _bridgeMsCryptoCleanup(args: RaiserValue[]): RaiserValue {
	cryptoCleanup();
	return raiserNil();
}

function _bridgeMsCryptoHashString(args: RaiserValue[]): RaiserValue {
	return boxString(encodedHash(unboxString(args[0]), unboxString(args[1]), unboxString(args[2])));
}

function _bridgeMsCryptoDigest(vm: RaiserVM): void {
	const algorithm = hostArgString(vm, 0);
	const data = hostArg(vm, 1).kind == RaiserValueKind.String ? hostArgText(vm, 1) : hostArgBytes(vm, 1);
	if (!isHashSupported(algorithm)) {
		hostReturnBytesToFill(vm, 0);
		return;
	}
	const view = (data.at as Readonly<Ptr<uint8>>)[0..data.len];
	const digest = digestSync(algorithm as HashAlgorithm, view);
	if (!digest.ok) {
		raiseFromHost(`internal: the ${algorithm} digest failed on ${data.len} bytes`, true);
		return;
	}
	const bytes: Readonly<Span<uint8>> = digest.value;
	const size = bytes.length as int64;
	const out = hostReturnBytesToFill(vm, size) as Ptr<uint8>;
	for (let i: int64 = 0; i < size; i++) out[i] = bytes[i];
}

function _bridgeMsCryptoRandomBytes(vm: RaiserVM): void {
	const size = hostArgInt(vm, 0);
	if (size < 0 || size > 2147483647) {
		raiseFromHost(`internal: the host function 'msCryptoRandomBytes' is asked for ${size} bytes`, true);
		return;
	}
	const out = (hostReturnBytesToFill(vm, size) as Ptr<uint8>)[0..size];
	try {
		randomInto(out, size as int32);
	} catch (e) {
		raiseFromHost(e.message, false);
	}
}

function _cryptoOctets(vm: RaiserVM, i: int32): uint8[] {
	const data = hostArg(vm, i).kind == RaiserValueKind.String ? hostArgText(vm, i) : hostArgBytes(vm, i);
	return bytesOf((data.at as Readonly<Ptr<uint8>>)[0..data.len]);
}

function _cryptoReturnBytes(vm: RaiserVM, bytes: Readonly<Span<uint8>>): void {
	const size = bytes.length as int64;
	const out = hostReturnBytesToFill(vm, size) as Ptr<uint8>;
	for (let i: int64 = 0; i < size; i++) out[i] = bytes[i];
}

function _bridgeMsCryptoEd25519Public(vm: RaiserVM): void {
	const seed = _cryptoOctets(vm, 0);
	const publicKey = ed25519PublicFromSeed(seed);
	wipeBytes(seed);
	_cryptoReturnBytes(vm, publicKey);
}

function _bridgeMsCryptoEd25519Sign(vm: RaiserVM): void {
	const seed = _cryptoOctets(vm, 0);
	const signature = ed25519Sign(seed, _cryptoOctets(vm, 1), _cryptoOctets(vm, 2));
	wipeBytes(seed);
	_cryptoReturnBytes(vm, signature);
}

function _bridgeMsCryptoEd25519Verify(vm: RaiserVM): void {
	hostReturnBool(vm, ed25519Verify(_cryptoOctets(vm, 0), _cryptoOctets(vm, 1), _cryptoOctets(vm, 2)));
}

// --- Macro Node child accessors ---
// childCount/childAt (std/meta) traverse a Node's children BY INDEX on the
// macro VM's flat wire, so a top-level helper
// shared between macros can walk nodes without engine-mode flat-field reads.
// A child slot is any Object field carrying a numeric "kind" (a Node), or
// each such element of an Array field (recursively, so Node[][] fields like
// typExprFieldDecorators are reachable), in field order. Metadata fields are
// never children; resolvedSym and nodeType ARE node-shaped, so telling them
// apart rests on isNodeWireMetaField (wire.ms). childAt returns the live heap ref, not a
// copy — mutations through it stick — and holds it for the caller, as a call result is owned.

function _isNodeShaped(arrHeap: RaiserArrayHeap, objHeap: RaiserObjectHeap, v: RaiserValue): boolean {
	if (v.kind != RaiserValueKind.Object) return false;
	const kindField = wireGet(arrHeap, objHeap, v.intVal, "kind");
	return kindField.kind == RaiserValueKind.Int || kindField.kind == RaiserValueKind.Float;
}

function _pushNodeShapedElems(objHeap: RaiserObjectHeap, arrHeap: RaiserArrayHeap, arrHandle: int64, out: RaiserValue[]): void {
	const len = heapArrayLen(arrHeap, arrHandle);
	for (let j = 0; j < len; j = j + 1) {
		const el = heapArrayGet(arrHeap, arrHandle, j);
		if (_isNodeShaped(arrHeap, objHeap, el)) {
			out.push(el);
		} else if (el.kind == RaiserValueKind.Array) {
			_pushNodeShapedElems(objHeap, arrHeap, el.intVal, out);
		}
	}
}

function _nodeChildSlots(vm: RaiserVM, h: int64): RaiserValue[] {
	const out: RaiserValue[] = [];
	const objHeap = vm.objectHeap;
	const arrHeap = vm.arrayHeap;
	const n = heapObjectFieldCount(objHeap, h);
	for (let i = 0; i < n; i = i + 1) {
		if (isNodeWireMetaField(heapObjectFieldNameAt(objHeap, h, i))) continue;
		const v = heapObjectFieldValueAt(arrHeap, objHeap, h, i);
		if (_isNodeShaped(arrHeap, objHeap, v)) {
			out.push(v);
		} else if (v.kind == RaiserValueKind.Array) {
			_pushNodeShapedElems(objHeap, arrHeap, v.intVal, out);
		}
	}
	return out;
}

function _bridgeMsNodeChildCount(vm: RaiserVM): void {
	const node = hostArgCount(vm) < 1 ? raiserNil() : hostArg(vm, 0);
	if (node.kind != RaiserValueKind.Object) { hostReturnInt(vm, 0); return; }
	hostReturnInt(vm, _nodeChildSlots(vm, node.intVal).length as int64);
}

function _bridgeMsNodeChildAt(vm: RaiserVM): void {
	const node = hostArgCount(vm) < 2 ? raiserNil() : hostArg(vm, 0);
	if (node.kind != RaiserValueKind.Object) { hostReturn(vm, raiserNil()); return; }
	const slots = _nodeChildSlots(vm, node.intVal);
	const i = unboxInt(hostArg(vm, 1));
	if (i < 0 || i >= slots.length) { hostReturn(vm, raiserNil()); return; }
	rcIncref(vm.arrayHeap, vm.objectHeap, slots[i]);
	hostReturn(vm, slots[i]);
}

// --- String bridges ---
// Bridges exist so `@comptime` code calling `s.trim()` etc. can
// dispatch through the CallHost path without falling into "Unknown host
// function" silent-nil. Full catalogue: docs/RAISER-GAP.md Phase 4.

function _bridgeMsStringTrim(vm: RaiserVM): void {
	hostReturnString(vm, hostArgString(vm, 0).trim());
}

function _bridgeMsStringTrimStart(vm: RaiserVM): void {
	hostReturnString(vm, hostArgString(vm, 0).trimStart());
}

function _bridgeMsStringTrimEnd(vm: RaiserVM): void {
	hostReturnString(vm, hostArgString(vm, 0).trimEnd());
}

function bridgeMsStringToLower(vm: RaiserVM): void {
	hostReturnString(vm, hostArgString(vm, 0).toLowerCase());
}

function bridgeMsStringToUpper(vm: RaiserVM): void {
	hostReturnString(vm, hostArgString(vm, 0).toUpperCase());
}

// indexOf: MS declares (s, sub, start: int64 = 0) — handle optional 3rd arg
function _bridgeMsStringIndexOf(vm: RaiserVM): void {
	const start = hostArgCount(vm) > 2 ? hostArg(vm, 2).intVal : 0;
	hostReturnInt(vm, hostArgString(vm, 0).indexOf(hostArgString(vm, 1), start as int32) as int64);
}

function _bridgeMsStringEquals(vm: RaiserVM): void {
	hostReturnBool(vm, hostArgString(vm, 0) == hostArgString(vm, 1));
}

function _bridgeMsStringCompare(vm: RaiserVM): void {
	const x = hostArgString(vm, 0);
	const y = hostArgString(vm, 1);
	hostReturnInt(vm, x == y ? 0 : x < y ? -1 : 1);
}

function _bridgeMsStringCharCodeAt(vm: RaiserVM): void {
	hostReturnInt(vm, hostArgString(vm, 0).charCodeAt(unboxInt(hostArg(vm, 1)) as int32) as int64);
}

function _bridgeMsStringPadStart(vm: RaiserVM): void {
	hostReturnString(vm, hostArgString(vm, 0).padStart(unboxInt(hostArg(vm, 1)) as int32, hostArgString(vm, 2)));
}

function _bridgeMsStringPadEnd(vm: RaiserVM): void {
	hostReturnString(vm, hostArgString(vm, 0).padEnd(unboxInt(hostArg(vm, 1)) as int32, hostArgString(vm, 2)));
}

function _bridgeMsStringParseInt(vm: RaiserVM): void {
	hostReturnInt(vm, (hostArgString(vm, 0).parseInt() as number) as int64);
}

function _bridgeMsStringParseFloat(vm: RaiserVM): void {
	hostReturnFloat(vm, hostArgString(vm, 0).parseFloat());
}

// --- Math bridges ---

function _bridgeFabs(vm: RaiserVM): void { hostReturnFloat(vm, Math.abs(hostArgFloat(vm, 0))); }
function _bridgeCeil(vm: RaiserVM): void { hostReturnFloat(vm, Math.ceil(hostArgFloat(vm, 0))); }
function _bridgeFloor(vm: RaiserVM): void { hostReturnFloat(vm, Math.floor(hostArgFloat(vm, 0))); }
function _bridgeTrunc(vm: RaiserVM): void { hostReturnFloat(vm, Math.trunc(hostArgFloat(vm, 0))); }
function _bridgeSqrt(vm: RaiserVM): void { hostReturnFloat(vm, Math.sqrt(hostArgFloat(vm, 0))); }
function _bridgeCbrt(vm: RaiserVM): void { hostReturnFloat(vm, Math.cbrt(hostArgFloat(vm, 0))); }
function _bridgePow(vm: RaiserVM): void { hostReturnFloat(vm, Math.pow(hostArgFloat(vm, 0), hostArgFloat(vm, 1))); }

function _powOverflow(): void {
	raiseFromHost("over- or underflow", true);
}

function _bridgePowSigned(vm: RaiserVM, exponentMax: int64): void {
	const exponent = hostArgInt(vm, 1);
	if (exponent < 0) {
		raiseFromHost(`value ${exponent} not in range 0 .. ${exponentMax}`, true);
		return;
	}
	let result: int64 = 1;
	let base = hostArgInt(vm, 0);
	let rest = exponent;
	while (true) {
		if ((rest & 1) != 0) {
			if (mulOverflowsI64(result, base)) { _powOverflow(); return; }
			result = int64Bits((result as uint64) * (base as uint64));
		}
		rest = rest >> 1;
		if (rest == 0) { hostReturnInt(vm, result); return; }
		if (mulOverflowsI64(base, base)) { _powOverflow(); return; }
		base = int64Bits((base as uint64) * (base as uint64));
	}
}

function _bridgeMsPowI64(vm: RaiserVM): void { _bridgePowSigned(vm, 9223372036854775807); }
function _bridgeMsPowI32(vm: RaiserVM): void { _bridgePowSigned(vm, 2147483647); }

function _bridgePowUnsigned(vm: RaiserVM, mask: uint64): void {
	let result: uint64 = 1;
	let base = (hostArgInt(vm, 0) as uint64) & mask;
	let rest = hostArgInt(vm, 1) as uint64;
	while (true) {
		if ((rest & 1) != 0) result = (result * base) & mask;
		rest = rest >> 1;
		if (rest == 0) { hostReturnInt(vm, int64Bits(result)); return; }
		base = (base * base) & mask;
	}
}

function _bridgeMsPowU64(vm: RaiserVM): void { _bridgePowUnsigned(vm, 18446744073709551615); }
function _bridgeMsPowU32(vm: RaiserVM): void { _bridgePowUnsigned(vm, 4294967295); }

function _bridgeExp(vm: RaiserVM): void { hostReturnFloat(vm, Math.exp(hostArgFloat(vm, 0))); }
function _bridgeExpm1(vm: RaiserVM): void { hostReturnFloat(vm, Math.expm1(hostArgFloat(vm, 0))); }
function _bridgeLog(vm: RaiserVM): void { hostReturnFloat(vm, Math.log(hostArgFloat(vm, 0))); }
function _bridgeLog1p(vm: RaiserVM): void { hostReturnFloat(vm, Math.log1p(hostArgFloat(vm, 0))); }
function _bridgeLog2(vm: RaiserVM): void { hostReturnFloat(vm, Math.log2(hostArgFloat(vm, 0))); }
function _bridgeLog10(vm: RaiserVM): void { hostReturnFloat(vm, Math.log10(hostArgFloat(vm, 0))); }
function _bridgeHypot(vm: RaiserVM): void { hostReturnFloat(vm, Math.hypot(hostArgFloat(vm, 0), hostArgFloat(vm, 1))); }
function _bridgeSin(vm: RaiserVM): void { hostReturnFloat(vm, Math.sin(hostArgFloat(vm, 0))); }
function _bridgeCos(vm: RaiserVM): void { hostReturnFloat(vm, Math.cos(hostArgFloat(vm, 0))); }
function _bridgeTan(vm: RaiserVM): void { hostReturnFloat(vm, Math.tan(hostArgFloat(vm, 0))); }
function _bridgeAsin(vm: RaiserVM): void { hostReturnFloat(vm, Math.asin(hostArgFloat(vm, 0))); }
function _bridgeAcos(vm: RaiserVM): void { hostReturnFloat(vm, Math.acos(hostArgFloat(vm, 0))); }
function _bridgeAtan(vm: RaiserVM): void { hostReturnFloat(vm, Math.atan(hostArgFloat(vm, 0))); }
function _bridgeAtan2(vm: RaiserVM): void { hostReturnFloat(vm, Math.atan2(hostArgFloat(vm, 0), hostArgFloat(vm, 1))); }
function _bridgeSinh(vm: RaiserVM): void { hostReturnFloat(vm, Math.sinh(hostArgFloat(vm, 0))); }
function _bridgeCosh(vm: RaiserVM): void { hostReturnFloat(vm, Math.cosh(hostArgFloat(vm, 0))); }
function _bridgeTanh(vm: RaiserVM): void { hostReturnFloat(vm, Math.tanh(hostArgFloat(vm, 0))); }
function _bridgeAsinh(vm: RaiserVM): void { hostReturnFloat(vm, Math.asinh(hostArgFloat(vm, 0))); }
function _bridgeAcosh(vm: RaiserVM): void { hostReturnFloat(vm, Math.acosh(hostArgFloat(vm, 0))); }
function _bridgeAtanh(vm: RaiserVM): void { hostReturnFloat(vm, Math.atanh(hostArgFloat(vm, 0))); }
function _bridgeFmod(vm: RaiserVM): void { hostReturnFloat(vm, hostArgFloat(vm, 0) % hostArgFloat(vm, 1)); }

function _bridgeMsStringFromCodePoint(vm: RaiserVM): void {
	const cp = unboxInt(hostArg(vm, 0));
	if (cp >= 0 && cp < 0x80) { hostReturn(vm, asciiCharString(cp as int64)); return; }
	hostReturnString(vm, fromCodePoint(cp));
}

// Tier 1 — string ↔ VM-heap byte-array kernels. These cross the VM-heap
// boundary (host zero-copy view vs VM heap array), which MS cannot express
// from either side; every derived string algorithm is Tier 2
// (std/core/string/shared.ms).
function _bridgeMsAsBytes(vm: RaiserVM): void {
	const arg = hostArg(vm, 0);
	const text = hostArgText(vm, 0);
	const heap = vm.arrayHeap;
	let handle = stringBytesHandle(heap, arg);
	if (handle == 0) {
		handle = heapAllocBytesOf(heap, text.at, text.len);
		setStringBytesHandle(heap, arg, handle);
	} else {
		heapArrayAssignBytes(heap, handle, text.at, text.len);
	}
	hostReturn(vm, raiserArray(handle));
}

function _bridgeMsRawString(vm: RaiserVM): void {
	const bytes = hostArgBytes(vm, 0);
	copyBytes(hostReturnTextToFill(vm, bytes.len), bytes.at, bytes.len);
}

function _bridgeMsAsString(vm: RaiserVM): void {
	const bytes = hostArgBytes(vm, 0);
	hostReturnString(vm, utf8String((bytes.at as Readonly<Ptr<uint8>>)[0..bytes.len], true));
}

// split: the std extension is pure MetaScript (std/core/string/shared.ms) and
// macros cannot import std, so the raiser dispatches here. The array lands in
// the active array heap; macro code reads it with .length/[i] as any array.
function _bridgeMsStringSplit(vm: RaiserVM): void {
	const parts = hostArgString(vm, 0).split(hostArgString(vm, 1));
	const arrHeap = vm.arrayHeap;
	const h = heapAllocArray(arrHeap);
	for (let i = 0; i < parts.length; i = i + 1) {
		heapArrayPush(arrHeap, h, heapAllocStoredString(arrHeap, parts[i]));
	}
	hostReturn(vm, raiserArray(h));
}

function _bridgeMsPerformanceNow(vm: RaiserVM): void {
	hostReturnFloat(vm, performance.now());
}

function _bridgeMsTimeNow(vm: RaiserVM): void {
	hostReturnFloat(vm, Date.now());
}

function _bridgeMsMathRandom(vm: RaiserVM): void {
	hostReturnFloat(vm, Math.random());
}

function _bridgeMsStringReplace(vm: RaiserVM): void {
	hostReturnString(vm, hostArgString(vm, 0).replace(hostArgString(vm, 1), hostArgString(vm, 2)));
}

function _bridgeMsStringReplaceAll(vm: RaiserVM): void {
	hostReturnString(vm, hostArgString(vm, 0).replaceAll(hostArgString(vm, 1), hostArgString(vm, 2)));
}

function _bridgeMsStringByteLength(vm: RaiserVM): void {
	hostReturnInt(vm, hostArgText(vm, 0).len);
}

function _bridgeMsStringByteAt(vm: RaiserVM): void {
	const text = hostArgText(vm, 0);
	const idx = hostArgInt(vm, 1);
	hostReturnInt(vm, idx < 0 || idx >= text.len ? -1 : (text.at as Ptr<uint8>)[idx] as int64);
}

function _bridgeStdHashFarm(vm: RaiserVM): void {
	hostReturnInt(vm, hashFarm(hostArgString(vm, 0)));
}

function _bridgeMsStringCodePointEnd(vm: RaiserVM): void {
	const text = hostArgText(vm, 0);
	const at = hostArgInt(vm, 1);
	const lead = (text.at as Ptr<uint8>)[at] as int64;
	const width: int64 = lead < 0x80 ? 1 : lead < 0xE0 ? 2 : lead < 0xF0 ? 3 : 4;
	hostReturnInt(vm, at + width <= text.len ? at + width : at + 1);
}

function _bridgeMsStringByteSlice(vm: RaiserVM): void {
	const text = hostArgText(vm, 0);
	const start = hostArgInt(vm, 1);
	const end = hostArgInt(vm, 2);
	const from = start < 0 ? 0 : start > text.len ? text.len : start;
	const to = end < from ? from : end > text.len ? text.len : end;
	if (wellFormedPrefix(((text.at + from) as Readonly<Ptr<uint8>>)[0..to - from], 0, true) == to - from) {
		copyBytes(hostReturnTextToFill(vm, to - from), text.at + from, to - from);
		return;
	}
	hostReturnString(vm, hostArgString(vm, 0).byteSlice(from as int32, to as int32));
}

function _bridgeMsStringByteIndexOf(vm: RaiserVM): void {
	const hay = hostArgText(vm, 0);
	const needle = hostArgText(vm, 1);
	const start = hostArgInt(vm, 2);
	if (needle.len == 0) { hostReturnInt(vm, start); return; }
	hostReturnInt(vm, findBytesFrom((hay.at as Readonly<Ptr<uint8>>)[0..hay.len], (needle.at as Readonly<Ptr<uint8>>)[0..needle.len], start < 0 ? 0 : start));
}

function _bridgeMsStringByteLastIndexOf(vm: RaiserVM): void {
	const hay = hostArgText(vm, 0);
	const needle = hostArgText(vm, 1);
	const startIdx = hostArgInt(vm, 2);
	if (needle.len == 0) { hostReturnInt(vm, hay.len); return; }
	let i = hay.len - needle.len;
	if (startIdx >= 0 && startIdx < i) i = startIdx;
	const hb = (hay.at as Readonly<Ptr<uint8>>)[0..hay.len];
	const nb = (needle.at as Readonly<Ptr<uint8>>)[0..needle.len];
	while (i >= 0 && !byteEqAt(hb, i, nb)) i -= 1;
	hostReturnInt(vm, i < 0 ? -1 : i);
}

function _bridgeMsUtf8Text(vm: RaiserVM): void {
	const raw = hostArg(vm, 0);
	const text = hostArgText(vm, 0);
	const surrogates = unboxBool(hostArg(vm, 1));
	const data = (text.at as Readonly<Ptr<uint8>>)[0..text.len];
	if (wellFormedPrefix(data, 0, surrogates) == text.len) {
		rcIncref(vm.arrayHeap, vm.objectHeap, raw);
		hostReturn(vm, raw);
		return;
	}
	hostReturnString(vm, utf8String(data, surrogates));
}

function _bridgeMsStringIsAscii(vm: RaiserVM): void {
	const text = hostArgText(vm, 0);
	const bytes = text.at as Readonly<Ptr<uint8>>;
	let i = asciiWords(bytes, text.len >> 3) << 3;
	while (i < text.len && bytes[i] < 0x80) i += 1;
	hostReturnBool(vm, i == text.len);
}

@include("runtime/core/string.h");
extern function msMemChr(hay: Readonly<Span<uint8>>, from: int64, end: int64, byte: uint8): int64;
extern function msEqualMem(a: Readonly<Span<uint8>>, b: Readonly<Span<uint8>>): boolean;
extern function msMemMismatch(a: Readonly<Span<uint8>>, b: Readonly<Span<uint8>>): int64;

function _bridgeMsMemChr(vm: RaiserVM): void {
	const hay = hostArgBytes(vm, 0);
	const from = hostArgInt(vm, 1);
	const end = hostArgInt(vm, 2);
	hostReturnInt(vm, msMemChr((hay.at as Readonly<Ptr<uint8>>)[0..hay.len], from, end, hostArgInt(vm, 3) as uint8));
}

function _bridgeMsMemEqAt(vm: RaiserVM): void {
	const hay = hostArgBytes(vm, 0);
	const needle = hostArgBytes(vm, 2);
	hostReturnBool(vm, byteEqAt((hay.at as Readonly<Ptr<uint8>>)[0..hay.len], hostArgInt(vm, 1), (needle.at as Readonly<Ptr<uint8>>)[0..needle.len]));
}

function _bridgeMsEqualMem(vm: RaiserVM): void {
	const a = hostArgBytes(vm, 0);
	const b = hostArgBytes(vm, 1);
	hostReturnBool(vm, msEqualMem((a.at as Readonly<Ptr<uint8>>)[0..a.len], (b.at as Readonly<Ptr<uint8>>)[0..b.len]));
}

function _bridgeMsMemMismatch(vm: RaiserVM): void {
	const a = hostArgBytes(vm, 0);
	const b = hostArgBytes(vm, 1);
	hostReturnInt(vm, msMemMismatch((a.at as Readonly<Ptr<uint8>>)[0..a.len], (b.at as Readonly<Ptr<uint8>>)[0..b.len]));
}

// --- Whole-function callbacks, keyed by the routine's qualified name ---
// The call site asks for the key before it compiles any body, so these std routines never
// become VM code; each callback serves every overload of its name (see hostRoutineKey).

function _callbackClampIndex(vm: RaiserVM): void {
	const i = unboxInt(hostArg(vm, 0));
	const len = unboxInt(hostArg(vm, 1));
	hostReturnInt(vm, (i < 0 ? 0 : i > len ? len : i) as int64);
}

function _callbackRepeat(vm: RaiserVM): void {
	hostReturnString(vm, hostArgString(vm, 0).repeat(unboxInt(hostArg(vm, 1)) as int32));
}

function _callbackReverse(vm: RaiserVM): void {
	hostReturnString(vm, hostArgString(vm, 0).reverse());
}

function _callbackEqualsIgnoreCase(vm: RaiserVM): void {
	hostReturnBool(vm, hostArgString(vm, 0).equalsIgnoreCase(hostArgString(vm, 1)));
}

function _callbackAsciiLower(vm: RaiserVM): void {
	hostReturnInt(vm, asciiLower(unboxInt(hostArg(vm, 0)) as int32) as int64);
}

function _callbackAsciiUpper(vm: RaiserVM): void {
	hostReturnInt(vm, asciiUpper(unboxInt(hostArg(vm, 0)) as int32) as int64);
}

function _callbackIsSpaceByte(vm: RaiserVM): void {
	hostReturnBool(vm, isSpaceByte(unboxInt(hostArg(vm, 0)) as int32));
}

function _callbackByteLastIndexOf(vm: RaiserVM): void {
	const startIdx = hostArgCount(vm) > 2 ? unboxInt(hostArg(vm, 2)) as int32 : -1;
	hostReturnInt(vm, hostArgString(vm, 0).byteLastIndexOf(hostArgString(vm, 1), startIdx) as int64);
}

function _arrayArg(v: RaiserValue): int64 {
	if (v.kind != RaiserValueKind.Array) throw new Error("internal: an array kernel was handed a non-array");
	return v.intVal;
}

function _numbersOf(vm: RaiserVM, v: RaiserValue): number[] {
	const heap = vm.arrayHeap;
	const h = _arrayArg(v);
	const out: number[] = [];
	const n = heapArrayLen(heap, h);
	for (let i = 0; i < n; i = i + 1) out.push(unboxFloat(heapArrayGet(heap, h, i)));
	return out;
}

function _stringsOf(vm: RaiserVM, v: RaiserValue): string[] {
	const heap = vm.arrayHeap;
	const h = _arrayArg(v);
	const out: string[] = [];
	const n = heapArrayLen(heap, h);
	for (let i = 0; i < n; i = i + 1) out.push(heapStringText(heap, heapArrayGet(heap, h, i)));
	return out;
}

function _bridgeNumberArrayIndexOf(vm: RaiserVM): void {
	hostReturnFloat(vm, _numbersOf(vm, hostArg(vm, 0)).indexOf(hostArgFloat(vm, 1)));
}

function _bridgeNumberArrayIncludes(vm: RaiserVM): void {
	hostReturnBool(vm, _numbersOf(vm, hostArg(vm, 0)).includes(hostArgFloat(vm, 1)));
}

function _bridgeNumberArrayCount(vm: RaiserVM): void {
	hostReturnFloat(vm, _numbersOf(vm, hostArg(vm, 0)).count(hostArgFloat(vm, 1)));
}

function _bridgeNumberArrayJoin(vm: RaiserVM): void {
	hostReturnString(vm, _numbersOf(vm, hostArg(vm, 0)).join(hostArgString(vm, 1)));
}

function _bridgeNumberArrayAt(vm: RaiserVM): void {
	const xs = _numbersOf(vm, hostArg(vm, 0));
	const idx = hostArgFloat(vm, 1);
	const i = idx < 0.0 ? xs.length + idx : idx;
	if (i < 0.0 || i >= xs.length) {
		raiseFromHost(`index ${idx} out of bounds (length ${xs.length})`, true);
		return;
	}
	hostReturnFloat(vm, xs[i as int32]);
}

function _bridgeRaiseRange(vm: RaiserVM): void {
	raiseFromHost(`value ${hostArg(vm, 0).intVal} not in range ${hostArg(vm, 1).intVal} .. ${hostArg(vm, 2).intVal}`, true);
}

function _hostFloat(v: RaiserValue): float64 {
	return v.kind == RaiserValueKind.Float ? v.floatVal : v.intVal as float64;
}

function _bridgeRaiseRangeF(vm: RaiserVM): void {
	raiseFromHost(`value ${_hostFloat(hostArg(vm, 0))} not in range ${hostArg(vm, 1).intVal} .. ${hostArg(vm, 2).intVal}`, true);
}

function _bridgeRaiseRangeU64(vm: RaiserVM): void {
	raiseFromHost(`value ${hostArg(vm, 0).intVal as uint64} not in range ${hostArg(vm, 1).intVal} .. ${hostArg(vm, 2).intVal}`, true);
}

function _bridgeRaiseRangeFToU64(vm: RaiserVM): void {
	raiseFromHost(`value ${_hostFloat(hostArg(vm, 0))} not in range 0 .. 18446744073709551615`, true);
}

function _bridgeRaiseIndexNotInteger(vm: RaiserVM): void {
	raiseFromHost(`index ${_hostFloat(hostArg(vm, 0))} is not an integer`, true);
}

function _bridgeRaiseSlice(vm: RaiserVM): void {
	raiseFromHost(`slice ${hostArg(vm, 0).intVal}..${hostArg(vm, 1).intVal} out of bounds (length ${hostArg(vm, 2).intVal})`, true);
}

function _bridgeRaiseField(vm: RaiserVM): void {
	const labels = hostArgString(vm, 1).split("|");
	const tag = unboxInt(hostArg(vm, 2));
	const label = tag >= 0 && tag < labels.length ? labels[tag as int32] : "";
	raiseFromHost(`${hostArgString(vm, 0)}${label}'`, true);
}

function _bridgeStringArrayIndexOf(vm: RaiserVM): void {
	hostReturnFloat(vm, _stringsOf(vm, hostArg(vm, 0)).indexOf(hostArgString(vm, 1)));
}

function _bridgeStringArrayIncludes(vm: RaiserVM): void {
	hostReturnBool(vm, _stringsOf(vm, hostArg(vm, 0)).includes(hostArgString(vm, 1)));
}

function _bridgeStringArrayLastIndexOf(vm: RaiserVM): void {
	const from = hostArgCount(vm) > 2 ? unboxInt(hostArg(vm, 2)) as int32 : -1;
	hostReturnFloat(vm, _stringsOf(vm, hostArg(vm, 0)).lastIndexOf(hostArgString(vm, 1), from));
}

function _bridgeStringArrayCount(vm: RaiserVM): void {
	hostReturnFloat(vm, _stringsOf(vm, hostArg(vm, 0)).count(hostArgString(vm, 1)));
}

function _bridgeStringArrayJoin(vm: RaiserVM): void {
	hostReturnString(vm, _stringsOf(vm, hostArg(vm, 0)).join(hostArgString(vm, 1)));
}

function _bridgeGenericArrayCheckedIndex(vm: RaiserVM): void {
	const len = heapArrayLen(vm.arrayHeap, _arrayArg(hostArg(vm, 0)));
	const idx = hostArgFloat(vm, 1);
	const i = idx < 0.0 ? len + idx : idx;
	if (i < 0.0 || i >= len) {
		raiseFromHost(`index ${idx} out of bounds (length ${len})`, true);
		return;
	}
	hostReturnInt(vm, i as int64);
}

function _bridgeStringLastIndexOf(vm: RaiserVM): void {
	const start = hostArgCount(vm) > 2 ? unboxInt(hostArg(vm, 2)) as int32 : -1;
	hostReturnInt(vm, hostArgString(vm, 0).lastIndexOf(hostArgString(vm, 1), start) as int64);
}

function registerArrayKernels(routines: HostRoutines): void {
	addRuntimeInPlace(routines, "msStringLastIndexOf", _bridgeStringLastIndexOf, HostCapability.Pure);
	addRuntimeInPlace(routines, "&msNumberArrayIndexOf", _bridgeNumberArrayIndexOf, HostCapability.Pure);
	addRuntimeInPlace(routines, "&msNumberArrayIncludes", _bridgeNumberArrayIncludes, HostCapability.Pure);
	addRuntimeInPlace(routines, "&msNumberArrayCount", _bridgeNumberArrayCount, HostCapability.Pure);
	addRuntimeInPlace(routines, "&msNumberArrayJoin", _bridgeNumberArrayJoin, HostCapability.Pure);
	addRuntimeInPlace(routines, "&msNumberArrayAt", _bridgeNumberArrayAt, HostCapability.Pure);
	addRuntimeInPlace(routines, "msRaiseRangeError", _bridgeRaiseRange, HostCapability.Pure);
	addRuntimeInPlace(routines, "msRaiseRangeErrorF", _bridgeRaiseRangeF, HostCapability.Pure);
	addRuntimeInPlace(routines, "msRaiseRangeErrorU64", _bridgeRaiseRangeU64, HostCapability.Pure);
	addRuntimeInPlace(routines, "msRaiseRangeErrorFToU64", _bridgeRaiseRangeFToU64, HostCapability.Pure);
	addRuntimeInPlace(routines, "msRaiseIndexNotInteger", _bridgeRaiseIndexNotInteger, HostCapability.Pure);
	addRuntimeInPlace(routines, "msRaiseSliceError", _bridgeRaiseSlice, HostCapability.Pure);
	addRuntimeInPlace(routines, "msRaiseFieldError", _bridgeRaiseField, HostCapability.Pure);
	addRuntimeInPlace(routines, "&msStringArrayIndexOf", _bridgeStringArrayIndexOf, HostCapability.Pure);
	addRuntimeInPlace(routines, "&msStringArrayIncludes", _bridgeStringArrayIncludes, HostCapability.Pure);
	addRuntimeInPlace(routines, "&msStringArrayLastIndexOf", _bridgeStringArrayLastIndexOf, HostCapability.Pure);
	addRuntimeInPlace(routines, "&msStringArrayCount", _bridgeStringArrayCount, HostCapability.Pure);
	addRuntimeInPlace(routines, "&msStringArrayJoin", _bridgeStringArrayJoin, HostCapability.Pure);
	addRuntimeInPlace(routines, "&msGenericArrayCheckedIndex", _bridgeGenericArrayCheckedIndex, HostCapability.Pure);
}

function registerStringCallbacks(routines: HostRoutines): void {
	addRuntimeInPlace(routines, "std/core/string/shared.clampIndex",   _callbackClampIndex, HostCapability.Pure);
	addRuntimeInPlace(routines, "std/core/string/caseText.trim",       _bridgeMsStringTrim, HostCapability.Pure);
	addRuntimeInPlace(routines, "std/core/string/caseText.trimStart",  _bridgeMsStringTrimStart, HostCapability.Pure);
	addRuntimeInPlace(routines, "std/core/string/caseText.trimEnd",    _bridgeMsStringTrimEnd, HostCapability.Pure);
	addRuntimeInPlace(routines, "std/core/string/caseText.toLowerCase", bridgeMsStringToLower, HostCapability.Pure);
	addRuntimeInPlace(routines, "std/core/string/caseText.toUpperCase", bridgeMsStringToUpper, HostCapability.Pure);
	addRuntimeInPlace(routines, "std/core/string/shared.repeat",       _callbackRepeat, HostCapability.Pure);
	addRuntimeInPlace(routines, "std/core/string/shared.reverse",      _callbackReverse, HostCapability.Pure);
	addRuntimeInPlace(routines, "std/core/string/shared.equalsIgnoreCase", _callbackEqualsIgnoreCase, HostCapability.Pure);
	addRuntimeInPlace(routines, "std/core/string/shared.asciiLower",   _callbackAsciiLower, HostCapability.Pure);
	addRuntimeInPlace(routines, "std/core/string/shared.asciiUpper",   _callbackAsciiUpper, HostCapability.Pure);
	addRuntimeInPlace(routines, "std/core/string/shared.isSpaceByte",  _callbackIsSpaceByte, HostCapability.Pure);
	addRuntimeInPlace(routines, "std/core/string/bytes.byteLength",    _bridgeMsStringByteLength, HostCapability.Pure);
	addRuntimeInPlace(routines, "std/core/string/bytes.byteAt",        _bridgeMsStringByteAt, HostCapability.Pure);
	addRuntimeInPlace(routines, "std/core/string/bytes.byteSlice",     _bridgeMsStringByteSlice, HostCapability.Pure);
	addRuntimeInPlace(routines, "std/core/string/bytes.byteLastIndexOf", _callbackByteLastIndexOf, HostCapability.Pure);
}

// --- Registry init ---
// Idempotent: subsequent calls are no-ops. Phase 5 invokes this on first
// @comptime block entry.

// Test-only: zero out bridge module state so successive tests start from a
// known baseline. Called from test setup alongside _resetHostRegistryForTests.
// Production code never calls this — module state is set lazily by each
// bridge invocation following the C runtime's thread-local contract.
export function _resetBridgeStateForTests(routines: HostRoutines): void {
	const slots = routines.slots;
	slots.lastFsErrno = 0;
	slots.spawnStdout = "";
	slots.spawnStderr = "";
	slots.spawnExitCode = 0;
	slots.spawnSignal = 0;
	slots.spawnOk = 0;
	slots.spawnPipeOk = 1;
}

function _unionSlotAllowed(arrHeap: RaiserArrayHeap, slots: RaiserValue, tag: int64): boolean {
	const n = heapArrayLen(arrHeap, slots.intVal);
	if (n == 0) return true;
	for (let i = 0; i < n; i = i + 1) {
		if (heapArrayGet(arrHeap, slots.intVal, i).intVal == tag) return true;
	}
	return false;
}

function _unionRead(vm: RaiserVM, maybe: boolean): void {
	const objHeap = vm.objectHeap;
	const arrHeap = vm.arrayHeap;
	const u = hostArg(vm, 0);
	if (maybe && u.kind == RaiserValueKind.Nil) { hostReturn(vm, raiserNil()); return; }
	const tag = wireGet(arrHeap, objHeap, u.intVal, "$tag").intVal;
	if (!_unionSlotAllowed(arrHeap, hostArg(vm, 1), tag)) {
		const label = heapArrayGet(arrHeap, hostArg(vm, 3).intVal, tag);
		raiseFromHost(hostArgString(vm, 2) + heapStringText(arrHeap, label) + "'", true);
		return;
	}
	hostReturn(vm, wireGet(arrHeap, objHeap, u.intVal, "$v"));
}

function _bridgeMsUnionRead(vm: RaiserVM): void {
	_unionRead(vm, false);
}

function _bridgeMsUnionReadMaybe(vm: RaiserVM): void {
	_unionRead(vm, true);
}

function _rangeBound(v: RaiserValue): int64 {
	return v.kind == RaiserValueKind.Float ? v.floatVal as int64 : v.intVal;
}

function _bridgeMsCheckRangeI32(vm: RaiserVM): void {
	const v = hostArg(vm, 0);
	const lo = _rangeBound(hostArg(vm, 1));
	const hi = _rangeBound(hostArg(vm, 2));
	const inRange = v.kind == RaiserValueKind.Float ? v.floatVal > (lo as float64) - 1.0 && v.floatVal < (hi as float64) + 1.0 : v.intVal >= lo && v.intVal <= hi;
	if (!inRange) {
		raiseFromHost(`value ${v.kind == RaiserValueKind.Float ? `${v.floatVal}` : `${v.intVal}`} not in range ${lo} .. ${hi}`, true);
		return;
	}
	hostReturn(vm, v.kind == RaiserValueKind.Float ? raiserInt(v.floatVal as int64) : v);
}

function _bridgeMsCheckRangeI32FromU64(vm: RaiserVM): void {
	const v = hostArg(vm, 0);
	if (v.intVal >= 0) { _bridgeMsCheckRangeI32(vm); return; }
	raiseFromHost(`value ${v.intVal as uint64} not in range ${_rangeBound(hostArg(vm, 1))} .. ${_rangeBound(hostArg(vm, 2))}`, true);
}

function _bridgeMsCheckIndexI64(vm: RaiserVM): void {
	const v = hostArg(vm, 0);
	if (v.kind != RaiserValueKind.Float) { hostReturn(vm, v); return; }
	const f = v.floatVal;
	if (!(f >= -9223372036854775808.0 && f < 9223372036854775808.0)) {
		raiseFromHost(`value ${f} not in range -9223372036854775808 .. 9223372036854775807`, true);
		return;
	}
	const i = f as int64;
	if ((i as float64) != f) {
		raiseFromHost(`index ${f} is not an integer`, true);
		return;
	}
	hostReturn(vm, raiserInt(i));
}

function isReceiverEnv(objHeap: RaiserObjectHeap, env: RaiserValue): boolean {
	return env.kind == RaiserValueKind.Object && heapObjectClass(objHeap, env.intVal).depth >= 0;
}

function closureAdaptee(arrHeap: RaiserArrayHeap, objHeap: RaiserObjectHeap, closure: RaiserValue): RaiserValue {
	let c = closure;
	while (c.kind == RaiserValueKind.Object) {
		const env = heapObjectGetField(arrHeap, objHeap, c.intVal, "env");
		if (env.kind != RaiserValueKind.Object || heapObjectClass(objHeap, env.intVal).name != ARITY_ADAPTER_LAYOUT) break;
		const adaptee = heapObjectGetField(arrHeap, objHeap, env.intVal, ADAPTEE_FIELD);
		if (adaptee.kind != RaiserValueKind.Object) break;
		c = adaptee;
	}
	return c;
}

function _bridgeMsClosureSame(vm: RaiserVM): void {
	const objHeap = vm.objectHeap;
	const arrHeap = vm.arrayHeap;
	const a = closureAdaptee(arrHeap, objHeap, hostArg(vm, 0));
	const b = closureAdaptee(arrHeap, objHeap, hostArg(vm, 1));
	if (a.kind != RaiserValueKind.Object || b.kind != RaiserValueKind.Object) { hostReturnBool(vm, raiserEqual(arrHeap, a, b)); return; }
	const envA = heapObjectGetField(arrHeap, objHeap, a.intVal, "env");
	const envB = heapObjectGetField(arrHeap, objHeap, b.intVal, "env");
	if (!raiserEqual(arrHeap, heapObjectGetField(arrHeap, objHeap, a.intVal, "fn"), heapObjectGetField(arrHeap, objHeap, b.intVal, "fn"))) { hostReturnBool(vm, false); return; }
	hostReturnBool(vm, raiserEqual(arrHeap, envA, envB) || (isReceiverEnv(objHeap, envA) && isReceiverEnv(objHeap, envB)));
}

function _bridgeMsMaybeGet(vm: RaiserVM): void {
	const v = hostArg(vm, 0);
	if (v.kind == RaiserValueKind.Nil) {
		raiseFromHost(hostArgString(vm, 1) + hostArgString(vm, 2) + "'", true);
		return;
	}
	hostReturn(vm, v);
}

function _bridgeMsIsArray(vm: RaiserVM): void {
	hostReturnBool(vm, hostArg(vm, 0).kind == RaiserValueKind.Array);
}

function _bridgeMsUnionWrapMaybe(vm: RaiserVM): void {
	const v = hostArg(vm, 0);
	if (v.kind == RaiserValueKind.Nil) { hostReturn(vm, raiserNil()); return; }
	const objHeap = vm.objectHeap;
	const arrHeap = vm.arrayHeap;
	const tag = hostArg(vm, 1);
	const handle = allocWireObject(objHeap, WIRE_UNION);
	wireSet(arrHeap, objHeap, handle, "$tag", tag);
	wireSet(arrHeap, objHeap, handle, "$v", v);
	rcIncref(arrHeap, objHeap, v);
	rcIncref(arrHeap, objHeap, tag);
	hostReturn(vm, raiserObject(handle));
}

const SYSTEM_ROUTED: readonly string[] = [
	"msFsExists", "msFsRealPath", "msFsIsFile", "msFsIsDir", "msFsIsExecutable", "msFsFileSize",
	"msFsModifiedTime", "msFsReadFile", "msFsLastErrno", "msFsWriteFileMode", "msFsChangedTime",
	"msFsChangeStamp", "std/fs.readFile", "std/fs.readRaw", "std/fs.readDir", "std/fs.exists",
	"std/fs.isFile", "std/fs.isDir", "std/fs.isExecutable", "std/fs.realpath", "std/fs.fileSize",
	"std/fs.modifiedTime", "std/fs.changedTime", "std/fs.changeStamp", "std/fs.writeFile", "std/fs.appendFile",
	"std/fs.copyFile", "std/fs.mkdir", "std/fs.ensureDir", "std/fs.rmdir", "std/fs.remove", "std/fs.removeAll",
	"std/fs.rename", "std/fs.symlink", "msFsCopyFile", "msFsMkdir", "msFsRmdir", "msFsRemove", "msFsRename",
	"msFsSymlink", "msFsReadDirEntries", "msProcessCwd", "msProcessGetEnv", "msProcessExecPath",
	"std/process/host.currentDirectory", "std/process/host.getEnv", "std/process/host.executablePath",
];

// The table the next VM reads, with the runtime bridges in it: the active one, or a fresh one made active when none is.
export function runtimeHostsActive(): HostRoutines {
	let routines = activeHostRoutines();
	if (routines == null) {
		routines = createHostRoutines();
		setActiveHostRoutines(routines);
	}
	registerRuntimeHosts(routines!);
	return routines!;
}

export function registerRuntimeHosts(routines: HostRoutines): void {
	if (routines.runtimeLoaded) return;
	const slots = routines.slots;

	addRuntimeInPlace(routines, "msUnionRead", _bridgeMsUnionRead, HostCapability.Pure);
	addRuntimeInPlace(routines, "msUnionReadMaybe", _bridgeMsUnionReadMaybe, HostCapability.Pure);
	addRuntimeInPlace(routines, "msUnionWrapMaybe", _bridgeMsUnionWrapMaybe, HostCapability.Pure);
	addRuntimeInPlace(routines, "msIsArray", _bridgeMsIsArray, HostCapability.Pure);
	addRuntimeInPlace(routines, "msMaybeGet", _bridgeMsMaybeGet, HostCapability.Pure);
	addRuntimeInPlace(routines, "msClosureSame", _bridgeMsClosureSame, HostCapability.Pure);
	addRuntimeInPlace(routines, "std/core/system.msCheckRangeI32", _bridgeMsCheckRangeI32, HostCapability.Pure);
	addRuntimeInPlace(routines, "msCheckRangeI32FromU64", _bridgeMsCheckRangeI32FromU64, HostCapability.Pure);
	addRuntimeInPlace(routines, "std/core/system.msCheckIndexI64", _bridgeMsCheckIndexI64, HostCapability.Pure);

	// fs predicates
	addRuntimeHost(routines, "msFsExists",         _bridgeMsFsExists, HostCapability.FileRead);
	addRuntimeHost(routines, "msFsRealPath",       _bridgeMsFsRealPath, HostCapability.FileRead);
	addRuntimeHost(routines, "msFsIsFile",         _bridgeMsFsIsFile, HostCapability.FileRead);
	addRuntimeHost(routines, "msFsIsDir",          _bridgeMsFsIsDir, HostCapability.FileRead);
	addRuntimeHost(routines, "msFsIsExecutable",   _bridgeMsFsIsExecutable, HostCapability.FileRead);
	addRuntimeHost(routines, "msFsFileSize",       _bridgeMsFsFileSize, HostCapability.FileRead);
	addRuntimeHost(routines, "msFsModifiedTime",   _bridgeMsFsModifiedTime, HostCapability.FileRead);
	// fs read/write/mutate + errno polling
	addRuntimeHost(routines, "msFsReadFile",       (args: RaiserValue[]): RaiserValue => _bridgeMsFsReadFile(slots, args), HostCapability.FileRead);
	addRuntimeHost(routines, "msFsLastErrno",      (args: RaiserValue[]): RaiserValue => _bridgeMsFsLastErrno(slots, args), HostCapability.FileRead);
	addRuntimeHost(routines, "msFsWriteFileMode",  (args: RaiserValue[]): RaiserValue => _bridgeMsFsWriteFileMode(slots, args));
	addRuntimeHost(routines, "msFsChangedTime",    _bridgeMsFsChangedTime, HostCapability.FileRead);
	addRuntimeHost(routines, "msFsChangeStamp",    _bridgeMsFsChangeStamp, HostCapability.FileRead);
	addRuntimeHost(routines, "std/fs.readFile",    (args: RaiserValue[]): RaiserValue => _stdFsReadFile(slots, args), HostCapability.FileRead);
	addRuntimeHost(routines, "std/fs.readRaw",     (args: RaiserValue[]): RaiserValue => _stdFsReadRaw(slots, args), HostCapability.FileRead);
	addRuntimeHost(routines, "std/fs.readLines",   (args: RaiserValue[]): RaiserValue => _stdFsReadLines(slots, args), HostCapability.FileRead);
	addRuntimeHost(routines, "std/fs.readDir",     _stdFsReadDir, HostCapability.FileRead);
	addRuntimeHost(routines, "std/fs.exists",      _stdFsExists, HostCapability.FileRead);
	addRuntimeHost(routines, "std/fs.isFile",      _stdFsIsFile, HostCapability.FileRead);
	addRuntimeHost(routines, "std/fs.isDir",       _stdFsIsDir, HostCapability.FileRead);
	addRuntimeHost(routines, "std/fs.isExecutable", _stdFsIsExecutable, HostCapability.FileRead);
	addRuntimeHost(routines, "std/fs.realpath",    _stdFsRealpath, HostCapability.FileRead);
	addRuntimeHost(routines, "std/fs.fileSize",    _stdFsFileSize, HostCapability.FileRead);
	addRuntimeHost(routines, "std/fs.modifiedTime", _stdFsModifiedTime, HostCapability.FileRead);
	addRuntimeHost(routines, "std/fs.changedTime", _stdFsChangedTime, HostCapability.FileRead);
	addRuntimeHost(routines, "std/fs.changeStamp", _stdFsChangeStamp, HostCapability.FileRead);
	addRuntimeHost(routines, "std/fs.writeFile",   _stdFsWriteFile);
	addRuntimeInPlace(routines, "std/fs.writeFileBytes", _stdFsWriteFileBytes);
	addRuntimeHost(routines, "std/fs.appendFile",  _stdFsAppendFile);
	addRuntimeHost(routines, "std/fs.writeLines",  _stdFsWriteLines);
	addRuntimeHost(routines, "std/fs.copyFile",    (args: RaiserValue[]): RaiserValue => _stdFsCopyFile(slots, args));
	addRuntimeHost(routines, "std/fs.copyFileExclusive", (args: RaiserValue[]): RaiserValue => _stdFsCopyFileExclusive(slots, args));
	addRuntimeHost(routines, "std/fs.writeFileExclusive", _stdFsWriteFileExclusive);
	addRuntimeHost(routines, "std/fs.chmod",       _stdFsChmod);
	addRuntimeHost(routines, "std/fs.mkdir",       _stdFsMkdir);
	addRuntimeHost(routines, "std/fs.mkdirExclusive", _stdFsMkdirExclusive);
	addRuntimeHost(routines, "std/fs.ensureDir",   _stdFsEnsureDir);
	addRuntimeHost(routines, "std/fs.rmdir",       _stdFsRmdir);
	addRuntimeHost(routines, "std/fs.remove",      _stdFsRemove);
	addRuntimeHost(routines, "std/fs.removeAll",   _stdFsRemoveAll);
	addRuntimeHost(routines, "std/fs.rename",      _stdFsRename);
	addRuntimeHost(routines, "std/fs.symlink",     _stdFsSymlink);
	addRuntimeHost(routines, "msFsChmod",          (args: RaiserValue[]): RaiserValue => _bridgeMsFsChmod(slots, args));
	addRuntimeHost(routines, "msFsCopyFile",       (args: RaiserValue[]): RaiserValue => _bridgeMsFsCopyFile(slots, args));
	addRuntimeHost(routines, "msFsCopyFileExclusive", (args: RaiserValue[]): RaiserValue => _bridgeMsFsCopyFileExclusive(slots, args));
	addRuntimeHost(routines, "msFsMkdir",          (args: RaiserValue[]): RaiserValue => _bridgeMsFsMkdir(slots, args));
	addRuntimeHost(routines, "msFsMkdirExclusive", (args: RaiserValue[]): RaiserValue => _bridgeMsFsMkdirExclusive(slots, args));
	addRuntimeHost(routines, "msFsRmdir",          (args: RaiserValue[]): RaiserValue => _bridgeMsFsRmdir(slots, args));
	addRuntimeHost(routines, "msFsRemove",         (args: RaiserValue[]): RaiserValue => _bridgeMsFsRemove(slots, args));
	addRuntimeHost(routines, "msFsRename",         (args: RaiserValue[]): RaiserValue => _bridgeMsFsRename(slots, args));
	addRuntimeHost(routines, "msFsSymlink",        (args: RaiserValue[]): RaiserValue => _bridgeMsFsSymlink(slots, args));
	addRuntimeHost(routines, "msFsReadDirEntries", (args: RaiserValue[]): RaiserValue => _bridgeMsFsReadDirEntries(slots, args), HostCapability.FileRead);
	// process accessors
	addRuntimeHost(routines, "msProcessCwd",       _bridgeMsProcessCwd);
	addRuntimeHost(routines, "msProcessPlatform",  _bridgeMsProcessPlatform, HostCapability.Local);
	addRuntimeHost(routines, "msProcessArch",      _bridgeMsProcessArch, HostCapability.Local);
	addRuntimeHost(routines, "msProcessExecPath",  _bridgeMsProcessExecPath);
	addRuntimeHost(routines, "msProcessPid",       _bridgeMsProcessPid, HostCapability.Local);
	addRuntimeHost(routines, "msProcessGetEnv",    (args: RaiserValue[]): RaiserValue => _bridgeMsProcessGetEnv(slots, args));
	// process spawn/exec
	addRuntimeHost(routines, "msProcessSpawnSync",    (args: RaiserValue[]): RaiserValue => _bridgeMsProcessSpawnSync(slots, args));
	addRuntimeHost(routines, "msProcSpawnGetOk",      (args: RaiserValue[]): RaiserValue => _bridgeMsProcSpawnGetOk(slots, args));
	addRuntimeHost(routines, "msProcSpawnGetPipeOk",  (args: RaiserValue[]): RaiserValue => _bridgeMsProcSpawnGetPipeOk(slots, args));
	addRuntimeHost(routines, "msProcSpawnGetErrno",   (args: RaiserValue[]): RaiserValue => _bridgeMsProcSpawnGetErrno(slots, args));
	addRuntimeHost(routines, "msProcSpawnGetUnsupported", (args: RaiserValue[]): RaiserValue => _bridgeMsProcSpawnGetUnsupported(slots, args));
	addRuntimeHost(routines, "msProcSpawnGetExitCode", (args: RaiserValue[]): RaiserValue => _bridgeMsProcSpawnGetExitCode(slots, args));
	addRuntimeHost(routines, "msProcSpawnGetSignal",  (args: RaiserValue[]): RaiserValue => _bridgeMsProcSpawnGetSignal(slots, args));
	addRuntimeHost(routines, "msProcSpawnGetStderr",  (args: RaiserValue[]): RaiserValue => _bridgeMsProcSpawnGetStderr(slots, args));
	// macro Node child accessors (std/meta childCount/childAt)
	addRuntimeInPlace(routines, "msNodeChildCount",      _bridgeMsNodeChildCount, HostCapability.Pure);
	addRuntimeInPlace(routines, "msNodeChildAt",         _bridgeMsNodeChildAt, HostCapability.Pure);
	// string ops — extension methods called as `s.trim()` etc.
	// Coverage: trim family + case + indexOf/contains/start/end + replace.
	// Hot paths (charAt/slice) stay hardcoded in raiser/expressions.ms for
	// direct-opcode performance.
	addRuntimeInPlace(routines, "msStringIndexOf",       _bridgeMsStringIndexOf, HostCapability.Pure);
	addRuntimeInPlace(routines, "msStringEquals",        _bridgeMsStringEquals, HostCapability.Pure);
	addRuntimeInPlace(routines, "msStringCompare",       _bridgeMsStringCompare, HostCapability.Pure);
	addRuntimeInPlace(routines, "msStringCharCodeAt",    _bridgeMsStringCharCodeAt, HostCapability.Pure);
	addRuntimeInPlace(routines, "msStringPadStart",      _bridgeMsStringPadStart, HostCapability.Pure);
	addRuntimeInPlace(routines, "msStringPadEnd",        _bridgeMsStringPadEnd, HostCapability.Pure);
	addRuntimeInPlace(routines, "msStringParseInt",      _bridgeMsStringParseInt, HostCapability.Pure);
	addRuntimeInPlace(routines, "msStringParseFloat",    _bridgeMsStringParseFloat, HostCapability.Pure);
	addRuntimeInPlace(routines, "msStringFromCodePoint", _bridgeMsStringFromCodePoint, HostCapability.Pure);
	addRuntimeInPlace(routines, "msPerformanceNow",      _bridgeMsPerformanceNow, HostCapability.Local);
	addRuntimeInPlace(routines, "msTimeNow",             _bridgeMsTimeNow, HostCapability.Local);
	addRuntimeInPlace(routines, "msMathRandom",          _bridgeMsMathRandom, HostCapability.Local);
	addRuntimeHost(routines, "msProcessArgv",         _bridgeMsProcessArgv, HostCapability.Local);
	addRuntimeHost(routines, "msProcessSelfCommand",  _bridgeMsProcessSelfCommand, HostCapability.Local);
	addRuntimeHost(routines, "msProcessSetEnv",       _bridgeMsProcessSetEnv);
	addRuntimeHost(routines, "msProcessUnsetEnv",     _bridgeMsProcessUnsetEnv);
	addRuntimeHost(routines, "msProcessEnvAt",        (args: RaiserValue[]): RaiserValue => _bridgeMsProcessEnvAt(slots, args));
	addRuntimeHost(routines, "msProcessExecFile",     (args: RaiserValue[]): RaiserValue => _bridgeMsProcessExecFile(slots, args));
	addRuntimeHost(routines, "msProcessSpawnSyncArgv", (args: RaiserValue[]): RaiserValue => _bridgeMsProcessSpawnSyncArgv(slots, args));
	addRuntimeHost(routines, "std/process.execFileResult", (args: RaiserValue[]): RaiserValue => _stdProcessExecFileResult(slots, args));
	// The C tier's OS leaves, keyed by routine: a @comptime in a C build runs std/process's .cms bodies.
	addRuntimeHost(routines, "std/process/host.currentDirectory", _bridgeMsProcessCwd);
	addRuntimeHost(routines, "std/process/host.platformName", _bridgeMsProcessPlatform, HostCapability.Local);
	addRuntimeHost(routines, "std/process/host.archName", _bridgeMsProcessArch, HostCapability.Local);
	addRuntimeHost(routines, "std/process/host.executablePath", _bridgeMsProcessExecPath);
	addRuntimeHost(routines, "std/process/host.processId", _bridgeMsProcessPid, HostCapability.Local);
	addRuntimeHost(routines, "std/process/host.getEnv", (args: RaiserValue[]): RaiserValue => _bridgeMsProcessGetEnv(slots, args));
	addRuntimeHost(routines, "std/process/host.setEnv", _stdProcessSetEnv);
	addRuntimeHost(routines, "std/process/host.unsetEnv", _stdProcessUnsetEnv);
	addRuntimeHost(routines, "std/process/host.argvList", _bridgeMsProcessArgv, HostCapability.Local);
	addRuntimeHost(routines, "std/process/native.spawnUnsupported", _stdProcessSpawnUnsupported, HostCapability.Pure);
	for (const side of ["posix", "windows"]) {
		addRuntimeHost(routines, `std/process/${side}.captureShell`, (args: RaiserValue[]): RaiserValue => _stdProcessCaptureShell(slots, args));
		addRuntimeHost(routines, `std/process/${side}.captureArgv`, (args: RaiserValue[]): RaiserValue => _stdProcessCaptureArgv(slots, args));
		addRuntimeHost(routines, `std/process/${side}.runInherited`, (args: RaiserValue[]): RaiserValue => _stdProcessRunInherited(slots, args));
	}
	addRuntimeHost(routines, "msProcChildSpawn", (args: RaiserValue[]): RaiserValue => _bridgeMsProcChildSpawn(slots, args), HostCapability.ChildProcess);
	addRuntimeHost(routines, 
		"msProcChildSpawnEnv", (args: RaiserValue[]): RaiserValue => _bridgeMsProcChildSpawnEnv(slots, args),
		HostCapability.ChildProcess,
	);
	addRuntimeHost(routines, "msProcChildIsUnsupported", _bridgeMsProcChildIsUnsupported);
	addRuntimeHost(routines, "msProcChildPid", (args: RaiserValue[]): RaiserValue => _bridgeMsProcChildPid(slots, args));
	addRuntimeHost(routines, "msProcChildErrno", (args: RaiserValue[]): RaiserValue => _bridgeMsProcChildErrno(slots, args));
	addRuntimeHost(routines, "msProcChildWritten", (args: RaiserValue[]): RaiserValue => _bridgeMsProcChildWritten(slots, args));
	addRuntimeHost(routines, "msProcChildWrite", (args: RaiserValue[]): RaiserValue => _bridgeMsProcChildWrite(slots, args));
	addRuntimeHost(routines, "msProcChildCloseStdin", (args: RaiserValue[]): RaiserValue => _bridgeMsProcChildCloseStdin(slots, args));
	addRuntimeHost(routines, "msProcChildRead", (args: RaiserValue[]): RaiserValue => _bridgeMsProcChildRead(slots, args));
	addRuntimeHost(routines, "msProcChildTake", (args: RaiserValue[]): RaiserValue => _bridgeMsProcChildTake(slots, args));
	addRuntimeHost(routines, "msProcChildWait", (args: RaiserValue[]): RaiserValue => _bridgeMsProcChildWait(slots, args));
	addRuntimeHost(routines, "msProcChildKill", (args: RaiserValue[]): RaiserValue => _bridgeMsProcChildKill(slots, args));
	addRuntimeHost(routines, "msProcChildExitCode", (args: RaiserValue[]): RaiserValue => _bridgeMsProcChildExitCode(slots, args));
	addRuntimeHost(routines, "msProcChildSignal", (args: RaiserValue[]): RaiserValue => _bridgeMsProcChildSignal(slots, args));
	addRuntimeHost(routines, "msProcChildPeakRss", (args: RaiserValue[]): RaiserValue => _bridgeMsProcChildPeakRss(slots, args));
	addRuntimeHost(routines, "msProcChildClose", (args: RaiserValue[]): RaiserValue => _bridgeMsProcChildClose(slots, args));
	addRuntimeHost(routines, "msProcChildFree", (args: RaiserValue[]): RaiserValue => _bridgeMsProcChildFree(slots, args));
	addRuntimeHost(routines, "msStdinDisableBuffering", (args: RaiserValue[]): RaiserValue => _bridgeMsStdinDisableBuffering(slots, args));
	addRuntimeHost(routines, "msReadLine",            _bridgeMsReadLine);
	addRuntimeInPlace(routines, "msReadBytes",    _bridgeMsReadBytes);
	addRuntimeHost(routines, "msStdinHasData",        _bridgeMsStdinHasData);
	addRuntimeHost(routines, "msWriteStdout",        _bridgeMsWriteStdout, HostCapability.Local);
	addRuntimeHost(routines, "msWriteStderr",        _bridgeMsWriteStderr, HostCapability.Local);
	addRuntimeHost(routines, "msEprintln",           _bridgeMsEprintln, HostCapability.Local);
	addRuntimeHost(routines, "msWarnln",             _bridgeMsEprintln, HostCapability.Local);
	addRuntimeHost(routines, "msZipReaderOpen",       (args: RaiserValue[]): RaiserValue => _bridgeMsZipReaderOpen(slots, args));
	addRuntimeHost(routines, "msZipReaderCount",      (args: RaiserValue[]): RaiserValue => _bridgeMsZipReaderCount(slots, args));
	addRuntimeHost(routines, "msZipReaderEntryName",  (args: RaiserValue[]): RaiserValue => _bridgeMsZipReaderEntryName(slots, args));
	addRuntimeHost(routines, "msZipReaderEntrySize",  (args: RaiserValue[]): RaiserValue => _bridgeMsZipReaderEntrySize(slots, args));
	addRuntimeHost(routines, "msZipReaderEntryIsDir", (args: RaiserValue[]): RaiserValue => _bridgeMsZipReaderEntryIsDir(slots, args));
	addRuntimeHost(routines, "msZipReaderFind",       (args: RaiserValue[]): RaiserValue => _bridgeMsZipReaderFind(slots, args));
	addRuntimeHost(routines, "msZipReaderExtract",    (args: RaiserValue[]): RaiserValue => _bridgeMsZipReaderExtract(slots, args));
	addRuntimeHost(routines, "msZipReaderClose",      (args: RaiserValue[]): RaiserValue => _bridgeMsZipReaderClose(slots, args));
	addRuntimeHost(routines, "msZipWriterNew",        (args: RaiserValue[]): RaiserValue => _bridgeMsZipWriterNew(slots, args));
	addRuntimeHost(routines, "msZipWriterAdd",        (args: RaiserValue[]): RaiserValue => _bridgeMsZipWriterAdd(slots, args));
	addRuntimeHost(routines, "msZipWriterFinalize",   (args: RaiserValue[]): RaiserValue => _bridgeMsZipWriterFinalize(slots, args));
	addRuntimeHost(routines, "msZipWriterClose",      (args: RaiserValue[]): RaiserValue => _bridgeMsZipWriterClose(slots, args));
	addRuntimeHost(routines, "msCryptoInit",          _bridgeMsCryptoInit, HostCapability.Local);
	addRuntimeHost(routines, "msCryptoCleanup",       _bridgeMsCryptoCleanup, HostCapability.Local);
	addRuntimeHost(routines, "msCryptoHashString",    _bridgeMsCryptoHashString, HostCapability.Local);
	addRuntimeInPlace(routines, "msCryptoDigest", _bridgeMsCryptoDigest, HostCapability.Local);
	addRuntimeInPlace(routines, "msCryptoRandomBytes", _bridgeMsCryptoRandomBytes, HostCapability.Local);
	addRuntimeInPlace(routines, "msCryptoEd25519Public", _bridgeMsCryptoEd25519Public, HostCapability.Local);
	addRuntimeInPlace(routines, "msCryptoEd25519Sign", _bridgeMsCryptoEd25519Sign, HostCapability.Local);
	addRuntimeInPlace(routines, "msCryptoEd25519Verify", _bridgeMsCryptoEd25519Verify, HostCapability.Local);
	addRuntimeInPlace(routines, "msStringSplit",         _bridgeMsStringSplit, HostCapability.Pure);
	addRuntimeInPlace(routines, "msStringReplace",       _bridgeMsStringReplace, HostCapability.Pure);
	addRuntimeInPlace(routines, "msStringReplaceAll",    _bridgeMsStringReplaceAll, HostCapability.Pure);
	addRuntimeInPlace(routines, "msStringByteLength",    _bridgeMsStringByteLength, HostCapability.Pure);
	addRuntimeInPlace(routines, "msStringByteAt",        _bridgeMsStringByteAt, HostCapability.Pure);
	addRuntimeInPlace(routines, "msStringCodePointEnd",  _bridgeMsStringCodePointEnd, HostCapability.Pure);
	addRuntimeInPlace(routines, "std/core/struct.hashFarm", _bridgeStdHashFarm, HostCapability.Pure);
	addRuntimeInPlace(routines, "msStringByteSlice",     _bridgeMsStringByteSlice, HostCapability.Pure);
	addRuntimeInPlace(routines, "msStringByteIndexOf",   _bridgeMsStringByteIndexOf, HostCapability.Pure);
	addRuntimeInPlace(routines, "msStringByteLastIndexOf", _bridgeMsStringByteLastIndexOf, HostCapability.Pure);
	addRuntimeInPlace(routines, "msStringIsAscii",       _bridgeMsStringIsAscii, HostCapability.Pure);
	addRuntimeInPlace(routines, "msUtf8Text",            _bridgeMsUtf8Text, HostCapability.Pure);
	addRuntimeInPlace(routines, "msMemChr",              _bridgeMsMemChr, HostCapability.Pure);
	addRuntimeInPlace(routines, "msMemEqAt",             _bridgeMsMemEqAt, HostCapability.Pure);
	addRuntimeInPlace(routines, "msEqualMem",            _bridgeMsEqualMem, HostCapability.Pure);
	addRuntimeInPlace(routines, "msMemMismatch",         _bridgeMsMemMismatch, HostCapability.Pure);
	addRuntimeInPlace(routines, "msAsBytes",             _bridgeMsAsBytes, HostCapability.Pure);
	registerStringCallbacks(routines);
	registerArrayKernels(routines);
	registerBigIntKernels(routines);
	registerNativeMapKernels(routines);
	addRuntimeInPlace(routines, "msAsString",           _bridgeMsAsString, HostCapability.Pure);
	addRuntimeInPlace(routines, "msRawString",           _bridgeMsRawString, HostCapability.Pure);
	// math (std/core/math externs + the float `%` / `**` lowerings)
	addRuntimeInPlace(routines, "fabs",  _bridgeFabs, HostCapability.Pure);
	addRuntimeInPlace(routines, "ceil",  _bridgeCeil, HostCapability.Pure);
	addRuntimeInPlace(routines, "floor", _bridgeFloor, HostCapability.Pure);
	addRuntimeInPlace(routines, "trunc", _bridgeTrunc, HostCapability.Pure);
	addRuntimeInPlace(routines, "sqrt",  _bridgeSqrt, HostCapability.Pure);
	addRuntimeInPlace(routines, "cbrt",  _bridgeCbrt, HostCapability.Pure);
	addRuntimeInPlace(routines, "pow",   _bridgePow, HostCapability.Pure);
	addRuntimeInPlace(routines, "msPowF64", _bridgePow, HostCapability.Pure);
	addRuntimeInPlace(routines, "msPowI64", _bridgeMsPowI64, HostCapability.Pure);
	addRuntimeInPlace(routines, "msPowI32", _bridgeMsPowI32, HostCapability.Pure);
	addRuntimeInPlace(routines, "msPowU64", _bridgeMsPowU64, HostCapability.Pure);
	addRuntimeInPlace(routines, "msPowU32", _bridgeMsPowU32, HostCapability.Pure);
	addRuntimeInPlace(routines, "exp",   _bridgeExp, HostCapability.Pure);
	addRuntimeInPlace(routines, "expm1", _bridgeExpm1, HostCapability.Pure);
	addRuntimeInPlace(routines, "log",   _bridgeLog, HostCapability.Pure);
	addRuntimeInPlace(routines, "log1p", _bridgeLog1p, HostCapability.Pure);
	addRuntimeInPlace(routines, "log2",  _bridgeLog2, HostCapability.Pure);
	addRuntimeInPlace(routines, "log10", _bridgeLog10, HostCapability.Pure);
	addRuntimeInPlace(routines, "hypot", _bridgeHypot, HostCapability.Pure);
	addRuntimeInPlace(routines, "sin",   _bridgeSin, HostCapability.Pure);
	addRuntimeInPlace(routines, "cos",   _bridgeCos, HostCapability.Pure);
	addRuntimeInPlace(routines, "tan",   _bridgeTan, HostCapability.Pure);
	addRuntimeInPlace(routines, "asin",  _bridgeAsin, HostCapability.Pure);
	addRuntimeInPlace(routines, "acos",  _bridgeAcos, HostCapability.Pure);
	addRuntimeInPlace(routines, "atan",  _bridgeAtan, HostCapability.Pure);
	addRuntimeInPlace(routines, "atan2", _bridgeAtan2, HostCapability.Pure);
	addRuntimeInPlace(routines, "sinh",  _bridgeSinh, HostCapability.Pure);
	addRuntimeInPlace(routines, "cosh",  _bridgeCosh, HostCapability.Pure);
	addRuntimeInPlace(routines, "tanh",  _bridgeTanh, HostCapability.Pure);
	addRuntimeInPlace(routines, "asinh", _bridgeAsinh, HostCapability.Pure);
	addRuntimeInPlace(routines, "acosh", _bridgeAcosh, HostCapability.Pure);
	addRuntimeInPlace(routines, "atanh", _bridgeAtanh, HostCapability.Pure);
	addRuntimeInPlace(routines, "fmod",  _bridgeFmod, HostCapability.Pure);
	for (const name of SYSTEM_ROUTED) routeHostIn(routines, name);
	routines.runtimeLoaded = true;
}

// --- Tests ---

import { raiserInt, raiserFloat, raiserConstString, RaiserValueKind } from "./value";
import { lookupHost, _resetHostRegistryForTests, takeHostRaise, addHostRoutine } from "./hostRegistry";
import { int64Bits } from "../utils/stdBackport";
import { mulOverflowsI64, execModule } from "./vm";
import { RaiserOpcode, RaiserInstruction, raiserABC, raiserABx } from "./bytecode";
import { makeTestModule } from "./module";

function runtimeHostsFresh(): HostRoutines {
	const routines = createHostRoutines();
	registerRuntimeHosts(routines);
	setActiveHostRoutines(routines);
	return routines;
}

function callHost(name: string, args: RaiserValue[]): RaiserVM {
	const code: RaiserInstruction[] = [];
	const consts: RaiserValue[] = [raiserConstString(name)];
	for (let i = 0; i < args.length; i = i + 1) {
		code.push(raiserABx(RaiserOpcode.LoadConst, i + 1, i + 1));
		consts.push(args[i]);
	}
	code.push(raiserABC(RaiserOpcode.CallHost, 0, 0, args.length));
	code.push(raiserABC(RaiserOpcode.Halt, 0, 0, 0));
	return execModule(makeTestModule(code, consts));
}

function callHostText(name: string, args: RaiserValue[]): string {
	const vm = callHost(name, args);
	if (vm.error != "") throw new Error(vm.error);
	return heapStringText(vm.arrayHeap, vm.exitValue);
}

test "registerRuntimeHosts registers fs predicates" {
	_resetHostRegistryForTests();
	runtimeHostsFresh();
	assert lookupHost("msFsExists") != null;
	assert lookupHost("msFsRealPath") != null;
	assert lookupHost("msFsIsFile") != null;
	assert lookupHost("msFsIsDir") != null;
}

test "registerRuntimeHosts registers process accessors" {
	_resetHostRegistryForTests();
	runtimeHostsFresh();
	assert lookupHost("msProcessCwd") != null;
	assert lookupHost("msProcessPlatform") != null;
	assert lookupHost("msProcessArch") != null;
	assert lookupHost("msProcessGetEnv") != null;
}

test "string padding bridges preserve native semantics" {
	runtimeHostsFresh();
	setActiveHostHeaps(createStructHeap(), createArrayHeap());
	assert lookupHost("msStringPadStart") != null;
	assert lookupHost("msStringPadEnd") != null;
	assert callHostText("msStringPadStart", [raiserConstString("42"), raiserInt(6), raiserConstString("0")]) == "000042";
	assert callHostText("msStringPadEnd", [raiserConstString("42"), raiserInt(5), raiserConstString("ab")]) == "42aba";
	assert callHostText("msStringPadStart", [raiserConstString("é"), raiserInt(3), raiserConstString("x")]) == "xxé";
	assert callHostText("msStringPadEnd", [raiserConstString("same"), raiserInt(7), raiserConstString("")]) == "same";
}

test "the enum range bridge raises for a float outside the range without converting it" {
	runtimeHostsFresh();
	assert callHost("std/core/system.msCheckRangeI32", [raiserFloat(0.0 / 0.0), raiserInt(0), raiserInt(2)]).error == "value NaN not in range 0 .. 2";
	assert callHost("std/core/system.msCheckRangeI32", [raiserFloat(1e300), raiserInt(0), raiserInt(2)]).error.endsWith(" not in range 0 .. 2");
	const inRange = callHost("std/core/system.msCheckRangeI32", [raiserFloat(2.5), raiserInt(0), raiserInt(2)]);
	assert inRange.error == "", inRange.error;
	assert inRange.exitValue.kind == RaiserValueKind.Int && inRange.exitValue.intVal == 2;
}

test "the index bridge stops a fractional, NaN or out-of-int64 number and passes a whole one as an int" {
	runtimeHostsFresh();
	assert callHost("std/core/system.msCheckIndexI64", [raiserFloat(1.5)]).error == "index 1.5 is not an integer";
	assert callHost("std/core/system.msCheckIndexI64", [raiserFloat(0.0 / 0.0)]).error == "value NaN not in range -9223372036854775808 .. 9223372036854775807";
	assert callHost("std/core/system.msCheckIndexI64", [raiserFloat(1e300)]).error.endsWith(" not in range -9223372036854775808 .. 9223372036854775807");
	const whole = callHost("std/core/system.msCheckIndexI64", [raiserFloat(2.0)]);
	assert whole.error == "", whole.error;
	assert whole.exitValue.kind == RaiserValueKind.Int && whole.exitValue.intVal == 2;
}

test "the raise routines the std range checks call report as the C runtime does" {
	runtimeHostsFresh();
	assert callHost("msRaiseRangeErrorF", [raiserFloat(2.5), raiserInt(0), raiserInt(2)]).error == "value 2.5 not in range 0 .. 2";
	assert callHost("msRaiseRangeErrorU64", [raiserInt(int64Bits(18446744073709551613)), raiserInt(-5), raiserInt(1)]).error == "value 18446744073709551613 not in range -5 .. 1";
	assert callHost("msRaiseRangeErrorFToU64", [raiserFloat(-1.0)]).error == "value -1 not in range 0 .. 18446744073709551615";
	assert callHost("msRaiseIndexNotInteger", [raiserFloat(1.5)]).error == "index 1.5 is not an integer";
	assert callHost("msRaiseSliceError", [raiserInt(3), raiserInt(1), raiserInt(4)]).error == "slice 3..1 out of bounds (length 4)";
}

test "the enum range bridge for a uint64 source reports a value past int64 unsigned and refuses it" {
	runtimeHostsFresh();
	assert callHost("msCheckRangeI32FromU64", [raiserInt(int64Bits(9223372036854775808)), raiserInt(0), raiserInt(2)]).error == "value 9223372036854775808 not in range 0 .. 2";
	assert callHost("msCheckRangeI32FromU64", [raiserInt(int64Bits(18446744073709551613)), raiserInt(-5), raiserInt(1)]).error == "value 18446744073709551613 not in range -5 .. 1";
	const inRange = callHost("msCheckRangeI32FromU64", [raiserInt(1), raiserInt(-5), raiserInt(1)]);
	assert inRange.error == "", inRange.error;
	assert inRange.exitValue.intVal == 1;
	assert callHost("msCheckRangeI32FromU64", [raiserInt(2), raiserInt(-5), raiserInt(1)]).error == "value 2 not in range -5 .. 1";
}

test "registerRuntimeHosts fills a table once, and keeps a routine its embedder put there first" {
	const routines = createHostRoutines();
	const own = (args: RaiserValue[]): RaiserValue => raiserInt(7);
	addHostRoutine(routines, "msEprintln", own, "");
	registerRuntimeHosts(routines);
	const size = routines.entries.size;
	registerRuntimeHosts(routines);
	assert routines.runtimeLoaded && routines.entries.size == size;
	assert routines.entries.get("msEprintln")!.fn([]).intVal == 7 && !routines.entries.get("msEprintln")!.runtime;
	assert routines.entries.get("msFsExists")!.runtime;
}

test "two tables keep their own errno, so a failed read in one leaves the other's poll at zero" {
	const a = createHostRoutines();
	const b = createHostRoutines();
	registerRuntimeHosts(a);
	registerRuntimeHosts(b);
	a.entries.get("msFsReadFile")!.fn([raiserConstString("/nonexistent/hostTable-slots")]);
	assert a.entries.get("msFsLastErrno")!.fn([]).intVal != 0;
	assert b.entries.get("msFsLastErrno")!.fn([]).intVal == 0;
}

test "bridgeMsFsRealPath resolves the working directory to itself" {
	_resetHostRegistryForTests();
	runtimeHostsFresh();
	const fn = lookupHost("msFsRealPath")!.fn;
	assert fn != null;
	const result = fn([raiserConstString(".")]);
	assert result.kind == RaiserValueKind.String;
	assert unboxString(result) == cwd();
}

test "bridgeMsFsRealPath returns empty for a missing path" {
	_resetHostRegistryForTests();
	runtimeHostsFresh();
	const fn = lookupHost("msFsRealPath")!.fn;
	assert fn != null;
	const result = fn([raiserConstString("/tmp/__nope_xyz__")]);
	assert result.kind == RaiserValueKind.String;
	assert unboxString(result) == "";
}

test "bridgeMsFsExists returns 1 for present file" {
	_resetHostRegistryForTests();
	runtimeHostsFresh();
	const fn = lookupHost("msFsExists")!.fn;
	assert fn != null;
	// README.md is in the project root, where tests run from.
	const result = fn([raiserConstString("README.md")]);
	assert result.kind == RaiserValueKind.Int;
	assert result.intVal == 1;
}

test "bridgeMsFsExists returns 0 for missing file" {
	_resetHostRegistryForTests();
	runtimeHostsFresh();
	const fn = lookupHost("msFsExists")!.fn;
	const result = fn([raiserConstString("/tmp/__definitely_does_not_exist_xyz123__")]);
	assert result.kind == RaiserValueKind.Int;
	assert result.intVal == 0;
}

test "bridgeMsProcessCwd returns non-empty string" {
	_resetHostRegistryForTests();
	runtimeHostsFresh();
	const fn = lookupHost("msProcessCwd")!.fn;
	const result = fn([]);
	assert result.kind == RaiserValueKind.String;
	assert unboxString(result).length > 0;
}

test "bridgeMsProcessPlatform returns known platform" {
	_resetHostRegistryForTests();
	runtimeHostsFresh();
	const fn = lookupHost("msProcessPlatform")!.fn;
	const result = fn([]);
	assert result.kind == RaiserValueKind.String;
	// Platform is one of darwin/linux/windows in practice.
	assert unboxString(result).length > 0;
}

test "bridgeMsProcessGetEnv missing var returns empty" {
	_resetHostRegistryForTests();
	runtimeHostsFresh();
	const fn = lookupHost("msProcessGetEnv")!.fn;
	const result = fn([raiserConstString("__NEVER_SET_VAR_QWXTY__")]);
	assert result.kind == RaiserValueKind.String;
	assert unboxString(result) == "";
}

// --- Phase 7 bridges: errno-poll pattern ---

test "bridgeMsFsReadFile present file + errno 0" {
	_resetHostRegistryForTests();
	runtimeHostsFresh();
	const read = lookupHost("msFsReadFile")!.fn;
	const errno = lookupHost("msFsLastErrno")!.fn;
	const r = read([raiserConstString("README.md")]);
	assert r.kind == RaiserValueKind.String;
	assert unboxString(r).length > 0;
	const e = errno([]);
	assert e.intVal == 0;
}

test "bridgeMsFsReadFile missing file + non-zero errno" {
	_resetHostRegistryForTests();
	runtimeHostsFresh();
	const read = lookupHost("msFsReadFile")!.fn;
	const errno = lookupHost("msFsLastErrno")!.fn;
	const r = read([raiserConstString("/tmp/__missing_xyz__")]);
	assert unboxString(r) == "";
	const e = errno([]);
	assert e.intVal != 0;
}

test "bridgeMsFsReadDirEntries returns newline-separated entries" {
	_resetHostRegistryForTests();
	runtimeHostsFresh();
	const fn = lookupHost("msFsReadDirEntries")!.fn;
	const r = fn([raiserConstString(".")]);
	assert r.kind == RaiserValueKind.String;
	assert unboxString(r).length > 0;
}

test "bridgeMsProcessSpawnSync registered" {
	_resetHostRegistryForTests();
	runtimeHostsFresh();
	// Just verify registration. Actual subprocess invocation is brittle inside
	// the test harness — covered by end-to-end @comptime smoke tests in
	// src/compiler/meta/comptime.ms where the bridge is exercised via the VM.
	assert lookupHost("msProcessSpawnSync") != null;
}

test "bridgeMsProcSpawnGet* state slots registered" {
	_resetHostRegistryForTests();
	runtimeHostsFresh();
	assert lookupHost("msProcSpawnGetOk") != null;
	assert lookupHost("msProcSpawnGetPipeOk") != null;
	assert lookupHost("msProcSpawnGetExitCode") != null;
	assert lookupHost("msProcSpawnGetSignal") != null;
	assert lookupHost("msProcSpawnGetStderr") != null;
}

// --- Audit-driven regression tests ---

test "I4 regression: msFsReadDirEntries missing path sets errno" {
	_resetHostRegistryForTests();
	_resetBridgeStateForTests(activeHostRoutines()!);
	runtimeHostsFresh();
	const readDirFn = lookupHost("msFsReadDirEntries")!.fn;
	const errno = lookupHost("msFsLastErrno")!.fn;
	const r = readDirFn([raiserConstString("/tmp/__never_exists_qpqp__")]);
	assert r.kind == RaiserValueKind.String;
	assert unboxString(r) == "";
	// Bug pre-fix: errno would be 0 here, masking failure
	assert errno([]).intVal != 0;
}

test "I4 regression: msFsReadDirEntries on file (not dir) sets errno" {
	_resetHostRegistryForTests();
	_resetBridgeStateForTests(activeHostRoutines()!);
	runtimeHostsFresh();
	const readDirFn = lookupHost("msFsReadDirEntries")!.fn;
	const errno = lookupHost("msFsLastErrno")!.fn;
	readDirFn([raiserConstString("README.md")]);  // path exists but is a file
	assert errno([]).intVal != 0;
}

test "I5 regression: bridge state reset clears errno" {
	_resetHostRegistryForTests();
	runtimeHostsFresh();
	const read = lookupHost("msFsReadFile")!.fn;
	const errno = lookupHost("msFsLastErrno")!.fn;
	read([raiserConstString("/tmp/__missing_yyy__")]);
	assert errno([]).intVal != 0;
	_resetBridgeStateForTests(activeHostRoutines()!);
	assert errno([]).intVal == 0;
}

test "errno cleared after successful read following failed read" {
	_resetHostRegistryForTests();
	_resetBridgeStateForTests(activeHostRoutines()!);
	runtimeHostsFresh();
	const read = lookupHost("msFsReadFile")!.fn;
	const errno = lookupHost("msFsLastErrno")!.fn;
	read([raiserConstString("/tmp/__missing_first__")]);
	assert errno([]).intVal != 0;
	read([raiserConstString("README.md")]);  // success — should clear errno
	assert errno([]).intVal == 0;
}

test "spawn state preserved across getter calls" {
	_resetHostRegistryForTests();
	_resetBridgeStateForTests(activeHostRoutines()!);
	runtimeHostsFresh();
	// Multi-getter sequence should return consistent state (no clobbering
	// between getOk → getExitCode → getStderr).
	const okFn = lookupHost("msProcSpawnGetOk")!.fn;
	const exitFn = lookupHost("msProcSpawnGetExitCode")!.fn;
	const stderrFn = lookupHost("msProcSpawnGetStderr")!.fn;
	// Initial state after reset
	assert okFn([]).intVal == 0;
	assert exitFn([]).intVal == 0;
	assert unboxString(stderrFn([])) == "";
}

test "closeHostChildren ends every child left open and the table refuses handles it did not issue" {
	_resetHostRegistryForTests();
	runtimeHostsFresh();
	const spawnFn = lookupHost("msProcChildSpawn")!.fn;
	const pidFn = lookupHost("msProcChildPid")!.fn;
	const heap = activeHostArrayHeap()!;
	const argv = heapAllocArray(heap);
	heapArrayPush(heap, argv, heapAllocStoredString(heap, "1000"));
	const id = spawnFn([raiserConstString(platform == "windows" ? "sleep" : "/bin/sleep"), raiserArray(argv), raiserConstString(""), raiserInt(0)]);
	assert id.intVal == activeHostRoutines()!.slots.children.length;
	const pid = pidFn([id]).intVal;
	assert pid > 0;
	assert takeHostRaise() == null;
	pidFn([raiserInt(id.intVal + 1)]);
	assert takeHostRaise()!.contains("is not a live child");
	closeHostChildren(activeHostRoutines());
	const listing = platform == "windows"
		? execFileResult("tasklist", ["/FI", `PID eq ${pid}`, "/NH", "/FO", "CSV"]).output.contains(`","${pid}",`) ? "running" : ""
		: execFileResult("/bin/ps", ["-o", "stat=", "-p", `${pid}`]).output.trim();
	assert listing == "";
	pidFn([id]);
	assert takeHostRaise()!.contains("is not a live child");
}

// --- .rms closure guard ---
// Every extern declared in a std .rms prelude must be executable when a
// macro calls it: a host bridge in this table, an opcode-intercepted name
// that never reaches CallHost, or on the deliberate dead list below (with
// its blocker). Keeps a new extern from going dead silently.

function scanRmsExternNames(src: string): string[] {
	const names: string[] = [];
	const needle = `from "`;
	let i = 0;
	while (i < src.length) {
		const at = src.indexOf(needle, i);
		if (at < 0) break;
		const start = at + needle.length;
		const endQuote = src.indexOf(`"`, start);
		if (endQuote < 0) break;
		const name = src.slice(start, endQuote);
		i = endQuote + 1;
		if (name.indexOf("/") >= 0) continue;  // module specifier (re-export), not an extern
		names.push(name);
	}
	return names;
}

function nameListed(list: string[], name: string): boolean {
	for (const x of list) {
		if (x == name) return true;
	}
	return false;
}

test "rms extern closure: declared externs are bridged, intercepted, or listed dead" {
	const root = resolveRuntimeDir();
	const stdPath = root != "" ? join(root, "std") : "std";
	const rmsFiles = [
		join(stdPath, "core/string/index.rms"),
		join(stdPath, "core/string/editNative.rms"),
		join(stdPath, "core/string/bytes.rms"),
		join(stdPath, "core/array/index.rms"),
		join(stdPath, "process/child.rms"),
		join(stdPath, "core/buffer/index.rms"),
		join(stdPath, "core/date/index.rms"),
		join(stdPath, "core/struct.ms"),
	];
	// Names the Raiser codegen intercepts to opcodes before CallHost.
	const intercepted: string[] = [
		"msStringEquals", "msStringCompareLt", "msStringCompareLe", // string == / < / <=
		"msStringCharAt", "msStringSlice",                // StrCharAt / StrSlice
		"&msGenericArrayPush",                            // ArrayPush
		"&msGenericArraySetLen",                          // ArraySetLen
		"&msGenericArrayPop", "&msGenericArrayShift",     // ArrayPop / ArrayShift
		"&msGenericArrayTake",                            // LoadIndex + StoreIndex of the typed zero
		"&msGenericArraySplice", "&msGenericArraySplice3", // ArraySplice / ArraySplice3
		"&msGenericArrayReverse",                         // ArrayReverse
	];
	// Deliberately dead — each needs work before it can come off this list.
	const knownDead: string[] = [
		"msStringParseFloat", "msStringParseInt",         // parsing not in the shared tier
		"msStringFromCodePoint",                          // needs a codepoint-to-UTF8 encoder
	];
	_resetHostRegistryForTests();
	runtimeHostsFresh();
	let checked = 0;
	for (const f of rmsFiles) {
		const r = readFile(f);
		assert r.ok;
		if (!r.ok) continue;
		for (const name of scanRmsExternNames(r.value)) {
			checked = checked + 1;
			const covered = lookupHost(name) != null
				|| nameListed(intercepted, name)
				|| nameListed(knownDead, name);
			assert covered, `${f}: ${name}`;
		}
	}
	assert checked >= 14;
}

test "cms extern closure: declared externs are bridged, intercepted, or listed unserved" {
	const root = resolveRuntimeDir();
	const stdPath = root != "" ? join(root, "std") : "std";
	const cmsFiles = [
		join(stdPath, "core/string/index.cms"),
		join(stdPath, "core/string/bytes.cms"),
		join(stdPath, "core/array/index.cms"),
	];
	const intercepted: string[] = [
		"msStringEquals", "msStringCompareLt", "msStringCompareLe", "msStringCharAt", "msStringSlice", "msStringCharCodeAt",
		"&msNumberArrayPush", "&msStringArrayPush", "&msUint8ArrayPush", "&msGenericArrayPush",
		"&msNumberArraySetLen", "&msStringArraySetLen", "&msGenericArraySetLen", "&msGenericArraySetLenUninit",
		"&msGenericArrayPop", "&msNumberArrayPop", "&msStringArrayPop",
		"&msNumberArrayShift", "&msStringArrayShift",
		"&msNumberArrayConcat", "&msStringArrayConcat",
		"&msNumberArrayFill", "&msStringArrayFill",
		"&msNumberArrayReverse", "&msStringArrayReverse",
		"&msNumberArraySlice", "&msStringArraySlice",
		"&msNumberArraySort", "&msStringArraySort",
		"&msNumberArraySplice", "&msNumberArraySplice3", "&msStringArraySplice", "&msStringArraySplice3", "&msUint8ArraySplice3",
	];
	const unserved: string[] = [
		"&msGenericArrayCapacity", "&msNumberArrayCapacity", "&msStringArrayCapacity", "msStringCapacity",
		"&msGenericArrayReserve",
		"&msGenericArrayRotate", "&msGenericArraySwap", "&msGenericArraySwapWith", "&msGenericArrayGiveUpEdges",
		"msSpanSwap", "msSpanSwapWith",
		"&msRefArraySplice3",
		"&msStringAppend", "&msStringSetLength", "&msStringSetSlice", "msStringSetSlice", "&msStringStripInPlace",
		"msStringNewUninit", "msMemCopyTo", "memcpy",
	];
	_resetHostRegistryForTests();
	runtimeHostsFresh();
	let checked = 0;
	for (const f of cmsFiles) {
		const r = readFile(f);
		assert r.ok;
		if (!r.ok) continue;
		for (const name of scanRmsExternNames(r.value)) {
			checked = checked + 1;
			const served = lookupHost(name) != null || nameListed(intercepted, name);
			assert served || nameListed(unserved, name), `${f}: ${name}`;
			if (nameListed(unserved, name)) assert lookupHost(name) == null, `${f}: ${name} is bridged now, drop it from the unserved list`;
		}
	}
	assert checked >= 60;
}
