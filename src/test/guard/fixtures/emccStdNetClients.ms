import { connect } from "std/core/websocket";

const page = await fetch("http://127.0.0.1:9/");
console.log(page.ok ? "fetched" : `fetch ${page.error.message}`);
const ws = await connect("ws://127.0.0.1:9/");
console.log(ws.ok ? "connected" : `websocket ${ws.error.message}`);
