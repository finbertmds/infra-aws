import { test } from "node:test";
import assert from "node:assert/strict";
import { createSseParser } from "../src/sse.js";

test("parses events split across chunks and skips heartbeats", () => {
  const seen = [];
  const feed = createSseParser((e, d) => seen.push([e, d]));
  feed('event: thread\ndata: {"thread_id":"t1"}\n\n: ping\n\nevent: tok');
  feed('en\ndata: {"text":"Xin "}\n\nevent: token\r\ndata: {"text":"chào"}\r\n\r\n');
  feed('event: done\ndata: {}\n\n');
  assert.deepEqual(seen, [
    ["thread", { thread_id: "t1" }],
    ["token", { text: "Xin " }],
    ["token", { text: "chào" }],
    ["done", {}],
  ]);
});
