// "Behind Pangolin": an app publishes no port; Newt joins its network and a blueprint makes it a
// private resource the Pangolin client reaches at https://<subdomain>.<domain>. And the Newt entry.
import { test } from "node:test";
import assert from "node:assert/strict";
import { loadCatalog, validateApp } from "../../tools/catalog.mjs";
import { buildPackage } from "../../core/package.mjs";
import { formModel, collectValues, visibleIn } from "../../core/form.mjs";

const FIX = new URL("../fixtures/catalog", import.meta.url).pathname;
const CAT = new URL("../../catalog", import.meta.url).pathname;
const hello = (await loadCatalog(FIX)).find((a) => a.id === "hello");
const all = await loadCatalog(CAT);
const newt = all.find((a) => a.id === "newt");
const base = { tz: "UTC", port: "8999", mem: "64m" };
const pg = { ...base, pangolin: true, subdomain: "hi", domain: "vps.example.com" };
const env = (f, k) => f["hello/quadlethub.env"].match(new RegExp(`^${k}=(.*)$`, "m"))?.[1];

test("form: apps with a web page get a 'Behind Pangolin' switch next to Traefik", () => {
  const ids = formModel(hello).map((f) => f.id);
  assert.ok(ids.includes("pangolin") && ids.includes("traefik"));
});

test("form: subdomain and domain show for either proxy, the Traefik port only for Traefik", () => {
  const f = Object.fromEntries(formModel(hello).map((x) => [x.id, x]));
  const on = (s) => (id) => visibleIn(f[id], s);
  const P = on({ traefik: false, pangolin: true }), T = on({ traefik: true, pangolin: false }), N = on({ traefik: false, pangolin: false });
  assert.deepEqual([P("subdomain"), P("domain"), P("port"), P("https_port"), P("clean_urls")], [true, true, false, false, false]);
  assert.deepEqual([T("subdomain"), T("port"), T("https_port")], [true, false, true]);
  assert.deepEqual([N("subdomain"), N("port")], [false, true]);
  assert.equal(visibleIn(f.https_port, true), true);   // the old boolean form still works
});

test("form: collectValues keeps pangolin mode's fields", () => {
  const fields = formModel(hello);
  const { values, errors } = collectValues(fields, { tz: "UTC", mem: "64m", traefik: "", pangolin: "true", subdomain: "hi", domain: "vps.example.com", port: "" });
  assert.deepEqual(errors, {});
  assert.equal(values.pangolin, true);
  assert.equal(values.subdomain, "hi");
  assert.equal(values.port, undefined);
});

test("package: behind Pangolin publishes nothing and ships Newt's drop-in and blueprint, no Traefik files", () => {
  const f = buildPackage(hello, pg, "");
  assert.doesNotMatch(f["hello/units/hello.container"], /PublishPort/);
  assert.equal(f["hello/newt/newt.container.d/hello.conf"], "[Container]\nNetwork=hello.network\n");
  assert.equal(f["hello/newt/blueprints/hello.yaml"],
    "  hello:\n    name: \"Hello\"\n    mode: http\n    destination: hello\n    destination-port: 8080\n" +
    "    full-domain: hi.vps.example.com\n    ssl: true\n    scheme: http\n");
  assert.ok(!Object.keys(f).some((k) => k.includes("/traefik/")));
  assert.equal(env(f, "QH_PANGOLIN"), "'1'");
  assert.equal(env(f, "QH_TRAEFIK"), "'0'");
  assert.equal(env(f, "QH_PORT"), "''");
  assert.equal(env(f, "QH_URL"), "'https://hi.vps.example.com'");
});

test("package: a home app's address behind Pangolin has no port, also with a DuckDNS domain", () => {
  const f = buildPackage(hello, { ...pg, domain: "myhome" }, "");
  assert.equal(env(f, "QH_URL"), "'https://hi.myhome.duckdns.org'");
});

test("package: Traefik and Pangolin at once is refused", () => {
  assert.throws(() => buildPackage(hello, { ...pg, traefik: true }, ""), /Traefik or Pangolin/);
});

test("package: Pangolin mode needs the domain", () => {
  assert.throws(() => buildPackage(hello, { ...base, pangolin: true, subdomain: "hi" }, ""), /domain/);
});

test("package: an app that needs HTTPS is fine behind Pangolin", () => {
  const f = buildPackage({ ...hello, requires_https: true }, pg, "");
  assert.equal(env(f, "QH_PANGOLIN"), "'1'");
});

test("package: plain and Traefik downloads say QH_PANGOLIN=0 and carry no Newt files", () => {
  for (const v of [base, { ...base, traefik: true, subdomain: "hi", domain: "myhome" }]) {
    const f = buildPackage(hello, v, "");
    assert.equal(env(f, "QH_PANGOLIN"), "'0'");
    assert.ok(!Object.keys(f).some((k) => k.includes("/newt/")));
  }
});

// ---- the Newt entry ----
const nv = { tz: "UTC", mem: "128m", domain: "vps.example.com" };
const unit = (v) => buildPackage(newt, { ...nv, ...v }, "")["newt/units/newt.container"];

test("newt: passes the catalog rules", () => {
  assert.deepEqual(validateApp(newt, all), []);
});

test("newt: at home it dials the public address", () => {
  const u = unit({});
  assert.match(u, /^Environment=PANGOLIN_ENDPOINT=https:\/\/pangolin\.vps\.example\.com$/m);
  assert.doesNotMatch(u, /AddHost/);
});

test("newt: on the Pangolin VPS itself it dials this host's 8443 (a container cannot reach its own public address)", () => {
  const u = unit({ on_vps: true });
  assert.match(u, /^Environment=PANGOLIN_ENDPOINT=https:\/\/pangolin\.vps\.example\.com:8443$/m);
  assert.match(u, /^AddHost=pangolin\.vps\.example\.com:host-gateway$/m);
});

test("newt: secrets from the environment, SSH off, clients on, blueprints from a folder, no capabilities", () => {
  const u = unit({});
  assert.match(u, /^Secret=newt_id,type=env,target=NEWT_ID$/m);
  assert.match(u, /^Secret=newt_secret,type=env,target=NEWT_SECRET$/m);
  assert.match(u, /^Environment=DISABLE_SSH=true$/m);
  assert.doesNotMatch(u, /DISABLE_CLIENTS/);
  assert.match(u, /^Environment=BLUEPRINT_FILE=\/blueprints\/blueprint\.yaml$/m);
  assert.match(u, /^Volume=%h\/\.config\/quadlethub\/newt\/blueprints:\/blueprints:ro,z$/m);
  assert.match(u, /^Environment=HOME=\/tmp$/m);
  assert.doesNotMatch(u, /AddCapability/);
});
