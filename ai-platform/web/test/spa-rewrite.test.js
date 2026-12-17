// Runs the CloudFront Function source (infra/modules/edge/functions) in Node.
import { test } from "node:test";
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";

const src = readFileSync(new URL("../../infra/modules/edge/functions/spa-rewrite.js", import.meta.url), "utf8");
const handler = new Function(`${src}; return handler;`)();
const run = (uri) => handler({ request: { uri, headers: {} } }).uri;

test("client routes fall back to index.html", () => {
  assert.equal(run("/"), "/index.html");
  assert.equal(run("/jobs/123"), "/index.html");
  assert.equal(run("/settings/"), "/index.html");
});

test("static files pass through", () => {
  assert.equal(run("/assets/index-abc.js"), "/assets/index-abc.js");
  assert.equal(run("/favicon.ico"), "/favicon.ico");
  assert.equal(run("/v1.2/page"), "/index.html");
});
