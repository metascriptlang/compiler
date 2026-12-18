// Runtime renames for the Raiser — `setTimeout`, `setInterval`, their clears, the async
// driver `msAsyncStart`, the actor verbs (stop, link, unlink, trapExits, monitor, demonitor, setIdleTimeout)
// and the name registry are externs the VM has no host function for: a host function cannot
// call a closure back. The calls are rewritten to the portable runtime in std/core/promise,
// which waits on a VM timer or runs the stepper from the event loop. Runs after the async
// bridge, which emits `msAsyncStart`.

import { Node, NodeKind, CallExprData } from "../../ast/node";
import { TransformContext } from "../context";
import { walkNode } from "../walker";
import { compilerProcRef } from "../util";

function runtimeNameOf(native: string): string {
	return match (native) {
		"msSetTimeout" => "msTimerSetTimeout",
		"msSetInterval" => "msTimerSetInterval",
		"msClearTimeout" => "msTimerClear",
		"msClearInterval" => "msTimerClear",
		"msAsyncStart" => "msRaiserAsyncStart",
		"msActorStop" => "msActorStop",
		"msActorLinkPid" => "msActorLink",
		"msActorUnlinkPid" => "msActorUnlink",
		"msActorTrapExits" => "msRaiserActorTrapExits",
		"msActorMonitorPid" => "msActorMonitor",
		"msActorDemonitorPid" => "msActorDemonitor",
		"msActorSetIdleTimeout" => "msRaiserActorSetIdleTimeout",
		"msActorRegisterName" => "msActorRegisterName",
		"msActorWhereis" => "msActorWhereis",
		"msActorUnregisterName" => "msActorUnregisterName",
		_ => "",
	};
}

function isNameRef(n: Node): boolean {
	return (n.kind == NodeKind.Identifier || n.kind == NodeKind.MemberExpr) && n.resolvedSym != null;
}

export function lowerRuntimeNames(program: Node, ctx: TransformContext): Node {
	const afterCalls = walkNode(program, (n: Node): Node => {
		if (n.kind != NodeKind.CallExpr) return n;
		const d = n.data as CallExprData;
		if (!isNameRef(d.callee)) return n;
		const runtime = runtimeNameOf(d.callee.resolvedSym!.nativeName);
		if (runtime == "") return n;
		d.callee = compilerProcRef(ctx, runtime, d.callee.location);
		return n;
	});
	return walkNode(afterCalls, (n: Node): Node => {
		if (!isNameRef(n)) return n;
		const runtime = runtimeNameOf(n.resolvedSym!.nativeName);
		if (runtime == "") return n;
		const ref = compilerProcRef(ctx, runtime, n.location);
		ref.nodeType = n.nodeType;
		return ref;
	});
}
