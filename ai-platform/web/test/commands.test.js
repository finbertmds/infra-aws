import { test } from "node:test";
import assert from "node:assert/strict";
import { completeCommand, isComplete, matchCommands } from "../src/commands.js";

const commands = [
  { name: "tao-bao-cao", description: "Tạo báo cáo mới", args_hint: "[số ngày 1-90]" },
  { name: "bao-cao", description: "Xem kết quả báo cáo của bạn", args_hint: "[id báo cáo]" },
  { name: "job", description: "Xem các job gần đây của bạn", args_hint: "" },
  { name: "dong-bo-van-don", description: "Đồng bộ dữ liệu vận đơn", args_hint: "" },
];
const names = (input) => matchCommands(commands, input).map((c) => c.name);

test("opens on a slash only and closes once the argument starts", () => {
  assert.deepEqual(names("/"), ["tao-bao-cao", "bao-cao", "job", "dong-bo-van-don"]);
  for (const input of ["", "xin chào", " /job", "/bao-cao ", "/bao-cao 1a2b"]) assert.deepEqual(names(input), []);
});

test("ranks name matches first and ignores case and Vietnamese marks", () => {
  assert.deepEqual(names("/bao"), ["bao-cao", "tao-bao-cao"]);
  assert.deepEqual(names("/BAO-CAO"), ["bao-cao", "tao-bao-cao"]);
  assert.deepEqual(names("/đồng"), ["dong-bo-van-don"]);
  assert.deepEqual(names("/xem"), ["bao-cao", "job"]);
  assert.deepEqual(names("/zzz"), []);
});

test("completes with a trailing space only when the command takes an argument", () => {
  assert.equal(completeCommand(commands[1]), "/bao-cao ");
  assert.equal(completeCommand(commands[2]), "/job");
  assert.ok(isComplete(commands[2], "/JOB"));
  assert.ok(!isComplete(commands[2], "/jo"));
});
