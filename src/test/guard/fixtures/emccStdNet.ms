import { createSocket, close, recvAsync, recvAsyncWithin, sendAsync, acceptAsync } from "std/net";

async function received(fd: int32): Promise<int32> {
	const once = await recvAsync(fd, 16);
	const bounded = await recvAsyncWithin(fd, 16, 20);
	return once.length + (bounded?.length ?? 0) as int32;
}

const fd = createSocket();
if (fd > 1000000) console.log(`received ${await received(fd)}`);
try { console.log(`sendAsync ${await sendAsync(fd, "ping")}`); } catch (e) { console.log(e.message); }
try { console.log(`acceptAsync ${await acceptAsync(fd)}`); } catch (e) { console.log(e.message); }
close(fd);
