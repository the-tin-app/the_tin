import { test } from "node:test";
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";

// The privacy policy's effective date is filled in on the day the change goes live (SETUP.md,
// Step 5). This fails CI until it is, so the placeholder can never be published.
test("privacy policy has a real effective date", () => {
  const html = readFileSync(new URL("../privacy/index.html", import.meta.url), "utf8");
  assert.doesNotMatch(html, /\[GO-LIVE DATE\]/, "set the effective date before this goes live");
  assert.match(html, /Effective (January|February|March|April|May|June|July|August|September|October|November|December) \d{1,2}, \d{4}/);
});
