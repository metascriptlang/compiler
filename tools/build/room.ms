import { option } from "std/build";
import { roomOverTheMeasuredPeak, treePeaksOption } from "../gate/lanes";

const gateRoomMib = option("gateRoomMib", "the MiB the gate's build may hold at once (its --maxrss); a node measured above it declares all of it and so runs alone; when 0, outside a gate, no node declares any", 0);
const measuredHere = treePeaksOption(option("treePeaks", "this host's measured whole-tree peaks, <node>:<MiB> comma-separated, as the gate gives them; each replaces the table's row", ""));
export function declaredRoom(node: string): number {
	return gateRoomMib > 0 ? Math.min(roomOverTheMeasuredPeak(node, measuredHere), gateRoomMib * 1024 * 1024) : 0;
}
