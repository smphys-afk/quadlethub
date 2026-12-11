import { test } from "node:test";
import assert from "node:assert/strict";
import { loadCatalog } from "../../tools/catalog.mjs";
import { formModel, collectValues } from "../../core/form.mjs";
import { buildPackage } from "../../core/package.mjs";

const FIX = new URL("../fixtures/catalog", import.meta.url).pathname;
const CAT = new URL("../../catalog", import.meta.url).pathname;
const hello = (await loadCatalog(FIX)).find((a) => a.id === "hello");
const traefikApp = (await loadCatalog(CAT)).find((a) => a.id === "traefik");
const byId = (fields, id) => fields.find((f) => f.id === id);

test("common fields come first, with defaults from the app", () => {
  const f = formModel(hello, {});
  assert.deepEqual(f.slice(0, 7).map((x) => x.id), ["tz", "port", "mem", "traefik", "pangolin", "subdomain", "domain"]);
  assert.equal(byId(f, "port").value, "8999");
  assert.equal(byId(f, "mem").value, "64m");
  assert.equal(byId(f, "subdomain").value, "hello");
  assert.equal(byId(f, "traefik").value, false);
  assert.equal(byId(f, "tz").value, Intl.DateTimeFormat().resolvedOptions().timeZone);
});

// HTTPS through Traefik (default) or through Pangolin: the switch stays usable, the note says why.
test("requires_https turns Traefik on by default, still switchable to Pangolin, with the reason", () => {
  const f = formModel({ ...hello, requires_https: true }, {});
  const t = byId(f, "traefik");
  assert.equal(t.value, true);
  assert.ok(!t.disabled);
  assert.match(t.note, /needs HTTPS \(browsers require it for logins\/passkeys\), so it runs behind Traefik or Pangolin/);
});

test("saved tz and domain are prefilled", () => {
  const f = formModel(hello, { tz: "Asia/Kolkata", domain: "myhome" });
  assert.equal(byId(f, "tz").value, "Asia/Kolkata");
  assert.equal(byId(f, "domain").value, "myhome");
});

test("app fields follow the common ones, then members", () => {
  const app = { ...hello, fields: [{ id: "media", label: "Media folder", type: "path", required: true }],
    members: [{ id: "worker", name: "Worker", default: false }] };
  const ids = formModel(app, {}).map((x) => x.id);
  assert.ok(ids.indexOf("media") > ids.indexOf("domain"));
  assert.equal(ids.at(-1), "worker");
  assert.equal(byId(formModel(app, {}), "worker").value, false);
});

test("the Traefik entry gets no Traefik checkbox and its own fields once", () => {
  const ids = formModel(traefikApp, {}).map((x) => x.id);
  assert.equal(ids.includes("traefik"), false);
  assert.equal(ids.includes("subdomain"), false);
  assert.equal(ids.filter((i) => i === "domain").length, 1);
  assert.equal(byId(formModel(traefikApp, {}), "https_port").value, "8443");
});

test("collectValues returns per-field errors from validateValue", () => {
  const f = formModel(hello, {});
  const { errors } = collectValues(f, { tz: "Not/AZone", port: "80", mem: "lots", traefik: "" });
  assert.match(errors.tz, /time zone/);
  assert.match(errors.port, /below 1024/);
  assert.match(errors.mem, /256m/);
});

test("collectValues skips fields hidden by the Traefik switch", () => {
  const f = formModel(hello, {});
  const plain = collectValues(f, { tz: "UTC", port: "9001", mem: "64m", traefik: "", subdomain: "", domain: "" });
  assert.deepEqual(plain.errors, {});
  assert.deepEqual(plain.values, { tz: "UTC", port: 9001, mem: "64m", traefik: false, pangolin: false });
  const tr = collectValues(f, { tz: "UTC", port: "x", mem: "64m", traefik: "true", subdomain: "hi", domain: "", https_port: "8443" });
  assert.deepEqual(Object.keys(tr.errors), ["domain"]);
});

test("collected values build a package", () => {
  const { values } = collectValues(formModel(hello, {}), { tz: "UTC", port: "9001", mem: "64m", traefik: "" });
  assert.match(buildPackage(hello, values, "#!/bin/bash\n")["hello/units/hello.container"], /^PublishPort=9001:8080$/m);
});

test("clean addresses box: on Traefik apps and the entry, remembered like the DuckDNS name", () => {
  const f = formModel(hello, {});
  assert.equal(byId(f, "clean_urls").type, "bool");
  assert.equal(byId(f, "clean_urls").show, "traefik");
  assert.equal(byId(f, "clean_urls").value, false);
  assert.equal(byId(formModel(hello, { clean_urls: true }), "clean_urls").value, true);
  assert.equal(byId(formModel(traefikApp, { clean_urls: true }), "clean_urls").value, true);
});
