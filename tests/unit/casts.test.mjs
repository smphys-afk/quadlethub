import { test } from "node:test";
import assert from "node:assert/strict";
import { readFile, readdir } from "node:fs/promises";
import { loadCatalog } from "../../tools/catalog.mjs";

const casts = new URL("../../site/public/casts/", import.meta.url);

test("every listed app has its install recording, and the whole stack has one", async () => {
  const apps = (await loadCatalog(new URL("../../catalog", import.meta.url).pathname)).filter((a) => !a.hidden);
  const have = new Set(await readdir(casts));
  for (const a of apps) assert.ok(have.has(`${a.id}.cast`), `no recording for ${a.id}`);
  assert.ok(have.has("full-stack.cast"));
});

test("recordings are clean: no retries or errors, no recording command, no secret values", async () => {
  for (const f of await readdir(casts)) {
    const text = await readFile(new URL(f, casts), "utf8");
    const header = JSON.parse(text.split("\n")[0]);
    assert.equal(header.command, undefined, f);
    assert.doesNotMatch(text, /retrying|setup\.sh:|demo-only|QH_SECRET_/i, f);
  }
});
