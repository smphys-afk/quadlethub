import { test } from "node:test";
import assert from "node:assert/strict";
import { loadCatalog, validateApp } from "../../tools/catalog.mjs";
import { buildPackage } from "../../core/package.mjs";

const CAT = new URL("../../catalog", import.meta.url).pathname;
const apps = await loadCatalog(CAT);
const traefik = apps.find((a) => a.id === "traefik");
const base = { tz: "UTC", mem: "128m", domain: "myhome" };
const pkg = (v) => buildPackage(traefik, { ...base, ...v }, "#!/bin/bash\n");

test("traefik entry passes the catalog validator", () => {
  assert.ok(traefik, "catalog/traefik exists");
  assert.deepEqual(validateApp(traefik, apps), []);
});

test("acme on: DuckDNS DNS challenge for the wildcard name", () => {
  const yml = pkg({ acme: true })["traefik/config/traefik.yml"];
  assert.match(yml, /provider: duckdns/);
  assert.match(yml, /\*\.myhome\.duckdns\.org/);
  assert.match(yml, /directory: \/etc\/traefik\/dynamic/);
});

test("acme off: no certificate resolver at all", () => {
  const yml = pkg({ acme: false })["traefik/config/traefik.yml"];
  assert.doesNotMatch(yml, /certificatesResolvers/);
  assert.doesNotMatch(yml, /certResolver/);
});

test("ports: publishes the chosen http/https ports and setup.sh checks them", () => {
  const files = pkg({ http_port: 8081, https_port: 9443 });
  const unit = files["traefik/units/traefik.container"];
  assert.match(unit, /^PublishPort=8081:8000$/m);
  assert.match(unit, /^PublishPort=9443:8443$/m);
  assert.match(files["traefik/quadlethub.env"], /^QH_EXTRA_PORTS='8081\/tcp 9443\/tcp'$/m);
});

test("http entrypoint redirects to the chosen https port", () => {
  assert.match(pkg({ https_port: 9443 })["traefik/config/traefik.yml"], /to: ":9443"/);
});

test("token reaches Traefik only as a mounted Podman secret, asked at install", () => {
  const files = pkg({});
  assert.match(files["traefik/units/traefik.container"], /^Secret=traefik_duckdns_token,type=mount/m);
  assert.match(files["traefik/units/traefik.container"], /^Environment=DUCKDNS_TOKEN_FILE=\/run\/secrets\/traefik_duckdns_token$/m);
  assert.match(files["traefik/quadlethub.env"], /^QH_SECRETS_ASK='traefik_duckdns_token'$/m);
});

test("the entry itself has no route or drop-in", () => {
  assert.ok(!Object.keys(pkg({})).some((p) => p.startsWith("traefik/traefik/")));
});

test("clean_urls: HTTP redirects to :443 (the redirect sends 443 on to Traefik)", () => {
  assert.match(pkg({ clean_urls: true })["traefik/config/traefik.yml"], /to: ":443"/);
  assert.match(pkg({})["traefik/config/traefik.yml"], /to: ":8443"/);
});

// Own domain: a full name (with a dot) in the domain field means a domain on Cloudflare.
test("own domain: Cloudflare DNS challenge for *.<domain>, token as a mounted secret", () => {
  const files = pkg({ acme: true, domain: "Home.Example.COM" });
  const yml = files["traefik/config/traefik.yml"];
  assert.match(yml, /provider: cloudflare/);
  assert.match(yml, /certResolver: cloudflare/);
  assert.match(yml, /main: "\*\.home\.example\.com"/);
  assert.doesNotMatch(yml, /duckdns/);
  const unit = files["traefik/units/traefik.container"];
  assert.match(unit, /^Secret=traefik_cloudflare_token,type=mount,uid=65532,gid=65532,mode=0400$/m);
  assert.match(unit, /^Environment=CF_DNS_API_TOKEN_FILE=\/run\/secrets\/traefik_cloudflare_token$/m);
  assert.doesNotMatch(unit, /duckdns/i);
  assert.match(files["traefik/quadlethub.env"], /^QH_SECRETS_ASK='traefik_cloudflare_token'$/m);
  assert.match(files["traefik/README.md"], /Cloudflare/);
  assert.doesNotMatch(files["traefik/README.md"], /duckdns\.org/);
});

test("DuckDNS stays the default: no Cloudflare bits, and a pasted myhome.duckdns.org is the DuckDNS name", () => {
  for (const domain of ["myhome", "myhome.duckdns.org"]) {
    const files = pkg({ acme: true, domain });
    assert.doesNotMatch(files["traefik/units/traefik.container"], /cloudflare/i);
    assert.match(files["traefik/config/traefik.yml"], /main: "\*\.myhome\.duckdns\.org"/);
    assert.match(files["traefik/quadlethub.env"], /^QH_SECRETS_ASK='traefik_duckdns_token'$/m);
  }
});

test("own domain: refuses names that are not domains", () => {
  for (const domain of ["home..example.com", "-x.example.com", "home.example.com/x", "home example.com", ".example.com"]) {
    assert.throws(() => pkg({ domain }), /domain/, domain);
  }
});
