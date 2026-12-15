import { argv, exit } from "std/process";
import { exists } from "std/fs";
import { closeWatch, nextChanges, watch } from "std/fs/watch";

if (argv.length != 3) {
	console.error("usage: landWait <queue directory> <name>: returns at the queue's next change, or at once when <name> has a result");
	exit(2);
}
const queue = argv[1];
const name = argv[2];
const watched = watch(queue, false);
if (!watched.ok) {
	console.error(`land-wait: ${watched.error.message}`);
	exit(2);
}
if (!exists(`${queue}/${name}.done`) && !exists(`${queue}/${name}.red`)) await nextChanges(watched.value);
closeWatch(watched.value);
