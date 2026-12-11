// The VPS path in the engine: vps / front_door / alternative_to keys, udp ports, the files a VPS zip carries.
import { test } from "node:test";
import assert from "node:assert/strict";
import { cp, mkdtemp, readFile, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { loadCatalog, validateApp } from "../../tools/catalog.mjs";
import { buildPackage, VPS_FILES } from "../../core/package.mjs";
import { formModel } from "../../core/form.mjs";

const FIX = new URL("../fixtures/catalog", import.meta.url).pathname;
const base = { tz: "UTC", port: "8999", mem: "64m", traefik: false };
const VPS = Object.fromEntries(VPS_FILES.map((f) => [f, `# ${f}\n`]));

// hello, turned into a VPS front door: app.yaml lines appended, the container's PublishPort made bare.
async function vpsHello({ yaml = "", container = (t) => t } = {}) {
  const dir = await mkdtemp(join(tmpdir(), "qh-vps-"));
  await cp(join(FIX, "hello"), join(dir, "hello"), { recursive: true });
  const y = join(dir, "hello", "app.yaml");
  await writeFile(y, (await readFile(y, "utf8")) + yaml);
  const c = join(dir, "hello", "hello.container");
  await writeFile(c, container(await readFile(c, "utf8")));
  return (await loadCatalog(dir))[0];
}
const bare = (t) => t.replace("{{^traefik}}\nPublishPort={{port}}:8080\n{{/traefik}}", "PublishPort={{port}}:8080");

test("VPS_FILES: the root helper, the redirect it calls and the fail2ban files", () => {
  assert.deepEqual(VPS_FILES, ["vps-prep.sh", "redirect.sh", "vps/fail2ban-pangolin-filter.conf", "vps/fail2ban-pangolin-jail.conf"]);
});

test("rejects: front_door without vps", async () => {
  const app = await vpsHello({ yaml: "front_door: true\n", container: bare });
  assert.ok(validateApp(app, [app]).some((e) => /front_door needs vps: true/.test(e)));
});

test("accepts: a VPS front door publishes its ports itself", async () => {
  const app = await vpsHello({ yaml: "vps: true\nfront_door: true\n", container: bare });
  assert.deepEqual(validateApp(app, [app]), []);
});

test("rejects: bare PublishPort on a VPS app that is not the front door", async () => {
  const app = await vpsHello({ yaml: "vps: true\n", container: bare });
  assert.ok(validateApp(app, [app]).some((e) => /PublishPort outside/.test(e)));
});

test("rejects: vps / front_door that are not true or false", async () => {
  const app = await vpsHello({ yaml: "vps: yes please\n" });
  assert.ok(validateApp(app, [app]).some((e) => /vps must be true or false/.test(e)));
});

test("pods: pasta is fine, host is not", async () => {
  const pod = (net) => async () => {
    const app = await vpsHello({ yaml: "vps: true\nfront_door: true\n", container: bare });
    app.templates["hello.pod"] = `[Pod]\nPodName=hello\nNetwork=${net}\n`;
    return validateApp(app, [app]);
  };
  assert.deepEqual(await pod("pasta")(), []);
  assert.ok((await pod("host")()).some((e) => /host's network/.test(e)));
});

test("extra_ports: proto is tcp or udp", async () => {
  const ok = await vpsHello({ yaml: "vps: true\nfront_door: true\n", container: bare });
  ok.extra_ports = [{ host: 51820, container: 51820, proto: "udp" }];
  assert.deepEqual(validateApp(ok, [ok]), []);
  ok.extra_ports = [{ host: 51820, container: 51820, proto: "sctp" }];
  assert.ok(validateApp(ok, [ok]).some((e) => /proto must be tcp or udp/.test(e)));
});

test("alternative_to: no port clash with the app it replaces, still with others", async () => {
  const app = await vpsHello({ yaml: "vps: true\nfront_door: true\nalternative_to: [traefik]\n", container: bare });
  app.extra_ports = [{ host: 8443, container: 8443 }];
  const traefik = { id: "traefik", port: null, extra_ports: [{ host: 8443 }], templates: {} };
  const other = { id: "other", port: null, extra_ports: [{ host: 8443 }], templates: {} };
  assert.ok(!validateApp(app, [app, traefik]).some((e) => /port 8443/.test(e)));
  assert.ok(validateApp(app, [app, other]).some((e) => /port 8443 used by other/.test(e)));
});

test("package: a VPS zip carries vps-prep.sh and friends, QH_VPS=1 and udp ports", async () => {
  const app = await vpsHello({ yaml: "vps: true\nfront_door: true\n", container: bare });
  app.extra_ports = [{ host: 51820, container: 51820, proto: "udp" }];
  const f = buildPackage(app, base, "#!/bin/bash\n", VPS);
  for (const p of VPS_FILES) assert.equal(f[`hello/${p}`], `# ${p}\n`);
  assert.match(f["hello/quadlethub.env"], /^QH_VPS='1'$/m);
  assert.match(f["hello/quadlethub.env"], /^QH_EXTRA_PORTS='51820\/udp'$/m);
});

test("package: a VPS app without the helper files is a build error, not a broken zip", async () => {
  const app = await vpsHello({ yaml: "vps: true\nfront_door: true\n", container: bare });
  assert.throws(() => buildPackage(app, base, "#!/bin/bash\n"), /vps-prep\.sh/);
});

test("package: home apps get QH_VPS=0 and no helper files", async () => {
  const app = (await loadCatalog(FIX)).find((a) => a.id === "hello");
  const f = buildPackage(app, base, "#!/bin/bash\n", VPS);
  assert.match(f["hello/quadlethub.env"], /^QH_VPS='0'$/m);
  assert.equal(f["hello/vps-prep.sh"], undefined);
});

test("package: a VPS front door cannot sit behind the home Traefik", async () => {
  const app = await vpsHello({ yaml: "vps: true\nfront_door: true\n", container: bare });
  assert.throws(() => buildPackage(app, { ...base, traefik: true, subdomain: "x", domain: "myhome" }, "", VPS), /VPS/);
});

test("package: post-start.sh.tmpl ships as config/post-start.sh", async () => {
  const app = await vpsHello({ yaml: "vps: true\nfront_door: true\n", container: bare });
  app.templates["post-start.sh.tmpl"] = "#!/usr/bin/env bash\necho done\n";
  assert.equal(buildPackage(app, base, "", VPS)["hello/config/post-start.sh"], "#!/usr/bin/env bash\necho done\n");
});

test("form: a VPS app has no 'Use Traefik' toggle", async () => {
  const app = await vpsHello({ yaml: "vps: true\nfront_door: true\n", container: bare });
  const ids = formModel(app).map((f) => f.id);
  assert.ok(!ids.includes("traefik") && !ids.includes("subdomain"));
});

// ---- the real Pangolin entry ----
const CAT = new URL("../../catalog", import.meta.url).pathname;
const all = await loadCatalog(CAT);
const pangolin = all.find((a) => a.id === "pangolin");
const pv = { tz: "UTC", mem: "1g", domain: "vps.example.com" };

test("pangolin: passes the catalog rules", () => {
  assert.deepEqual(validateApp(pangolin, all), []);
});

test("pangolin: config.yml has no secret and the spec's settings", () => {
  const c = buildPackage(pangolin, pv, "", VPS)["pangolin/config/config.yml"];
  assert.doesNotMatch(c, /secret:/);
  for (const re of [/anonymous_usage: false/, /allow_raw_resources: false/, /log_failed_attempts: true/,
    /internal_hostname: "localhost"/, /dashboard_url: "https:\/\/pangolin\.vps\.example\.com"/,
    /base_endpoint: "pangolin\.vps\.example\.com"/, /cert_resolver: "cloudflare"/]) assert.match(c, re);
});

test("pangolin: the server secret is a generated Podman secret, read from the environment", () => {
  const f = buildPackage(pangolin, pv, "", VPS);
  assert.match(f["pangolin/units/pangolin.container"], /^Secret=pangolin_server_secret,type=env,target=SERVER_SECRET$/m);
  assert.match(f["pangolin/quadlethub.env"], /^QH_SECRETS_GEN='pangolin_server_secret:64:hex'$/m);
});

test("pangolin: Gerbil gets NET_ADMIN and nothing else", () => {
  const g = buildPackage(pangolin, pv, "", VPS)["pangolin/units/gerbil.container"];
  assert.deepEqual(g.split("\n").filter((l) => l.startsWith("AddCapability=")), ["AddCapability=NET_ADMIN"]);
  assert.match(g, /^DropCapability=ALL$/m);
});

test("pangolin: the domain is normalised, a wildcard is refused", () => {
  const c = buildPackage(pangolin, { ...pv, domain: "VPS.Example.com." }, "", VPS)["pangolin/config/config.yml"];
  assert.match(c, /base_domain: "vps\.example\.com"/);
  assert.throws(() => buildPackage(pangolin, { ...pv, domain: "*.vps.example.com" }, "", VPS), /domain/);
});

test("pangolin: Let's Encrypt email only when given; no certificate resolver with acme off", () => {
  const t = (v) => buildPackage(pangolin, { ...pv, ...v }, "", VPS)["pangolin/config/traefik_config.yml"];
  assert.doesNotMatch(t({}), /email:/);
  assert.match(t({ acme_email: "me@example.com" }), /email: "me@example\.com"/);
  assert.doesNotMatch(t({ acme: false }), /certificatesResolvers/);
  const d = buildPackage(pangolin, { ...pv, acme: false }, "", VPS)["pangolin/config/traefik-dynamic.yml"];
  assert.doesNotMatch(d, /certResolver/);
});

test("pangolin: every dashboard router asks for the one wildcard certificate", () => {
  // A router with certResolver but no domains makes Traefik fetch a second, per-name certificate,
  // which puts pangolin.<domain> in the public certificate logs.
  const d = buildPackage(pangolin, pv, "", VPS)["pangolin/config/traefik-dynamic.yml"];
  const routers = d.split(/\n    (?=[a-z]+-router:)/).slice(1);
  assert.equal(routers.length, 3);
  for (const r of routers) assert.match(r, /certResolver: \S+\n\s+domains:\n\s+- main: "\*\./, r.split(":")[0]);
});

test("pangolin: the DNS token secret follows the provider", () => {
  const cf = buildPackage(pangolin, pv, "", VPS);
  assert.match(cf["pangolin/units/pangolin-traefik.container"], /pangolin_cloudflare_token/);
  assert.match(cf["pangolin/quadlethub.env"], /^QH_SECRETS_ASK='pangolin_cloudflare_token'$/m);
  const duck = buildPackage(pangolin, { ...pv, domain: "myhome" }, "", VPS);
  assert.match(duck["pangolin/units/pangolin-traefik.container"], /pangolin_duckdns_token/);
});

test("pangolin: README carries the EE licence line and link", () => {
  const r = buildPackage(pangolin, pv, "", VPS)["pangolin/README.md"];
  assert.match(r, /Free for personal and hobbyist use, and for businesses\s+making less than \$100K USD gross annual revenue\./);
  assert.match(r, /https:\/\/pangolin\.net\/fcl/);
  assert.match(r, /AGPL-3/);
});
