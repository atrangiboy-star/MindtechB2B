import test from "node:test";
import assert from "node:assert/strict";
import { csvRpcPayload, parseCsv } from "../src/csvImport.ts";

test("accepts Task and Title headers and preserves both columns", () => {
  const parsed = parseCsv("Task,Title,Owner\nBuild API,Backend API,Anita\n");
  assert.deepEqual(parsed.headers, ["Task", "Title", "Owner"]);
  assert.deepEqual(parsed.rows, [["Build API", "Backend API", "Anita"]]);
});

test("accepts completely custom headers without a system field", () => {
  const parsed = parseCsv("Ticket Code,Client Segment\nA-17,Enterprise\n");
  assert.deepEqual(parsed.headers, ["Ticket Code", "Client Segment"]);
  assert.deepEqual(parsed.rows, [["A-17", "Enterprise"]]);
});

test("retains additional custom columns and their values", () => {
  const parsed = parseCsv("Task,Region,Estimate,Notes\nReview,West,3.5,Keep this text\n");
  assert.equal(parsed.headers.length, 4);
  assert.deepEqual(parsed.rows[0], ["Review", "West", "3.5", "Keep this text"]);
});

test("handles more than twenty columns without dropping any", () => {
  const headers = Array.from({ length: 25 }, (_, index) => `Field ${index + 1}`);
  const values = Array.from({ length: 25 }, (_, index) => `Value ${index + 1}`);
  const parsed = parseCsv(`${headers.join(",")}\n${values.join(",")}\n`);
  assert.deepEqual(parsed.headers, headers);
  assert.deepEqual(parsed.rows[0], values);
});

test("builds a payload for valid unmatched columns without mapping", () => {
  const sourceText = "Order Number,Owner Team,Closed?\n1001,Support,no\n";
  const parsed = parseCsv(sourceText);
  const payload = csvRpcPayload(sourceText, parsed);
  assert.deepEqual(payload.headers, ["Order Number", "Owner Team", "Closed?"]);
  assert.deepEqual(payload.rows, [["1001", "Support", "no"]]);
  assert.equal(payload.sourceText, sourceText);
});

test("rejects an empty CSV", () => {
  assert.throws(() => parseCsv("\uFEFF\r\n  \r\n"), /CSV contains no data/);
  assert.throws(() => parseCsv("Task,Owner\n"), /no data rows/);
});

test("reports corrupted quoted fields as parse errors", () => {
  assert.throws(() => parseCsv('Name,Notes\nOne,"unfinished\n'), /quoted field was not closed/);
  assert.throws(() => parseCsv('Name,Notes\nOne,"quoted"tail\n'), /unexpected text after a quoted field/);
});

