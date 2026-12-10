import { test } from "node:test";
import assert from "node:assert/strict";
import JSZip from "jszip";
import { loadCatalog } from "../../tools/catalog.mjs";
import { buildPackage, buildZip } from "../../core/package.mjs";
import { RenderError } from "../../core/render.mjs";

const FIX = new URL("../fixtures/catalog", import.meta.url).pathname;
const hello = (await loadCatalog(FIX)).find((a) => a.id === "hello");
const SETUP = "#!/bin/bash\necho setup\n";
const base = { tz: "UTC", port: "8999", mem: "64m", traefik: false };

function env(files, key) {
  const m = files["hello/quadlethub.env"].match(new RegExp(`^${key}=(.*)$`, "m"));
  return m ? m[1] : undefined;
}

test("plain mode publishes the port and has no Traefik files", () => {
  const f = buildPackage(hello, base, SETUP);
  assert.match(f["hello/units/hello.container"], /^PublishPort=8999:8080$/m);
  assert.ok(f["hello/units/hello.network"]);
  assert.equal(f["hello/setup.sh"], SETUP);
  assert.match(f["hello/README.md"], /port 8999/);
  assert.equal(Object.keys(f).some((k) => k.startsWith("hello/traefik/")), false);
  assert.equal(env(f, "QH_TRAEFIK"), "'0'");
  assert.equal(env(f, "QH_URL"), "'http://__HOST__:8999'");
  assert.equal(env(f, "QH_SECRETS_GEN"), "'hello_admin:48'");
  assert.equal(env(f, "QH_SERVICE"), "'hello'");
});

test("traefik mode: no port, drop-in, route, https URL", () => {
  const f = buildPackage(hello, { ...base, traefik: true, subdomain: "hi", domain: "myhome" }, SETUP);
  assert.doesNotMatch(f["hello/units/hello.container"], /PublishPort/);
  assert.equal(f["hello/traefik/traefik.container.d/hello.conf"], "[Container]\nNetwork=hello.network\n");
  const route = f["hello/traefik/dynamic/hello.yml"];
  assert.match(route, /Host\(`hi\.myhome\.duckdns\.org`\)/);
  assert.match(route, /certResolver: duckdns/);
  assert.match(route, /domains:\n\s+- main: "\*\.myhome\.duckdns\.org"/);
  assert.match(route, /url: http:\/\/hello:8080/);
  assert.equal(env(f, "QH_URL"), "'https://hi.myhome.duckdns.org:8443'");
  assert.equal(env(f, "QH_TRAEFIK"), "'1'");
});

test("acme off leaves the certificate resolver out", () => {
  const f = buildPackage(hello, { ...base, traefik: true, subdomain: "hi", domain: "myhome", acme: false }, SETUP);
  assert.doesNotMatch(f["hello/traefik/dynamic/hello.yml"], /certResolver/);
});

test("https 443 gives a URL without port", () => {
  const f = buildPackage(hello, { ...base, traefik: true, subdomain: "hi", domain: "myhome", https_port: "443" }, SETUP);
  assert.equal(env(f, "QH_URL"), "'https://hi.myhome.duckdns.org'");
});

test("requires_https app without Traefik is refused", () => {
  assert.throws(() => buildPackage({ ...hello, requires_https: true }, base, SETUP), /needs HTTPS/);
});

test("invalid values are listed", () => {
  assert.throws(() => buildPackage(hello, { ...base, port: "80", tz: "Mars/Base" }, SETUP),
    (e) => e instanceof RenderError && /port:/.test(e.message) && /tz:/.test(e.message));
});

test("injection attempt in a value is refused", () => {
  assert.throws(() => buildPackage(hello, { ...base, tz: "UTC\nExec=/bin/sh" }, SETUP), /tz:/);
});

test("zip round trip keeps files and makes setup.sh executable", async () => {
  const f = buildPackage(hello, base, SETUP);
  const zip = await JSZip.loadAsync(await buildZip(f, JSZip));
  assert.deepEqual(Object.keys(zip.files).filter((k) => !zip.files[k].dir).sort(), Object.keys(f).sort());
  assert.equal(await zip.file("hello/units/hello.container").async("string"), f["hello/units/hello.container"]);
  assert.equal(zip.files["hello/setup.sh"].unixPermissions & 0o777, 0o755);
});

test("public_url: the exact browser origin for apps that must know it (passkeys, links)", () => {
  const app = { ...hello, templates: { ...hello.templates, "README.md.tmpl": "U={{public_url}}" } };
  const t = { ...base, traefik: true, subdomain: "hi", domain: "myhome" };
  assert.equal(buildPackage(app, t, SETUP)["hello/README.md"], "U=https://hi.myhome.duckdns.org:8443");
  assert.equal(buildPackage(app, { ...t, https_port: "443" }, SETUP)["hello/README.md"], "U=https://hi.myhome.duckdns.org");
  assert.equal(buildPackage(app, base, SETUP)["hello/README.md"], "U=");
});

test("public_host: the Host header the browser sends behind Traefik (no :443)", () => {
  const app = { ...hello, templates: { ...hello.templates, "README.md.tmpl": "H={{public_host}}" } };
  const t = { ...base, traefik: true, subdomain: "hi", domain: "myhome" };
  assert.equal(buildPackage(app, t, SETUP)["hello/README.md"], "H=hi.myhome.duckdns.org:8443");
  assert.equal(buildPackage(app, { ...t, https_port: "443" }, SETUP)["hello/README.md"], "H=hi.myhome.duckdns.org");
  assert.equal(buildPackage(app, base, SETUP)["hello/README.md"], "H=");
});

test("start page: the env file carries the description and the in-network status URL", () => {
  const f = buildPackage(hello, base, SETUP);
  assert.equal(env(f, "QH_DESCRIPTION"), "'A tiny web server that echoes the request back; used to test QuadletHub itself.'");
  assert.equal(env(f, "QH_MONITOR"), "'http://hello:8080/'");
  const t = buildPackage(hello, { ...base, traefik: true, subdomain: "hi", domain: "myhome" }, SETUP);
  assert.equal(env(t, "QH_MONITOR"), "'http://hello:8080/'");
});

test("an asked secret of an app id with a dash gets a valid shell variable name", () => {
  const app = { ...hello, id: "my-app", secrets: [{ name: "tok", ask: "Token" }] };
  const f = buildPackage(app, base, SETUP);
  const text = f["my-app/quadlethub.env"];
  assert.match(text, /^QH_SECRETS_ASK='my-app_tok'$/m);          // the Podman secret keeps its name
  assert.match(text, /^QH_PROMPT_my_app_tok='Token'$/m);         // the variable uses "_"
  for (const line of text.split("\n").filter((l) => l && !l.startsWith("#")))
    assert.match(line, /^[A-Za-z_][A-Za-z0-9_]*=/, `not a shell assignment: ${line}`);
});

// Pod apps (arr): members with a web port of their own.
const pod = { ...hello, id: "stack", service: "stack",
  members: [{ id: "alpha", name: "Alpha", port: { host: 7001, container: 7000, path: "/" } },
            { id: "beta", name: "Beta", port: { host: 7002, container: 7002 } },
            { id: "gamma", name: "Gamma" }] };
const tvals = { ...base, traefik: true, subdomain: "main", domain: "myhome", https_port: "8443" };

test("members with a port get their own Traefik route; unchecked members none", () => {
  const f = buildPackage(pod, { ...tvals, beta: false }, SETUP);
  const yml = f["stack/traefik/dynamic/stack.yml"];
  assert.match(yml, /Host\(`main\.myhome\.duckdns\.org`\)/);
  assert.match(yml, /Host\(`alpha\.myhome\.duckdns\.org`\)/);
  assert.match(yml, /url: http:\/\/stack:7000$/m);
  assert.doesNotMatch(yml, /beta/);
  assert.doesNotMatch(yml, /gamma/);
});

test("plain mode checks the ports of checked members only", () => {
  const f = buildPackage(pod, { ...base, alpha: true, beta: false }, SETUP);
  const extra = f["stack/quadlethub.env"].match(/^QH_EXTRA_PORTS=(.*)$/m)[1];
  assert.match(extra, /7001\/tcp/);
  assert.doesNotMatch(extra, /7002/);
  const t = buildPackage(pod, tvals, SETUP)["stack/quadlethub.env"].match(/^QH_EXTRA_PORTS=(.*)$/m)[1];
  assert.doesNotMatch(t, /700/);
});

test("member url variables for READMEs", () => {
  const app = { ...pod, templates: { ...pod.templates, "README.md.tmpl": "A={{alpha_url}}|B={{beta_url}}" } };
  assert.equal(buildPackage(app, tvals, SETUP)["stack/README.md"], "A=https://alpha.myhome.duckdns.org:8443|B=https://beta.myhome.duckdns.org:8443");
  assert.equal(buildPackage(app, base, SETUP)["stack/README.md"], "A=|B=");
});

test("a generated secret may be hex (keys that must be hex, e.g. Infisical's)", () => {
  const app = { ...hello, secrets: [{ name: "admin", generate: 48 }, { name: "key", generate: 32, charset: "hex" }] };
  assert.equal(env(buildPackage(app, base, SETUP), "QH_SECRETS_GEN"), "'hello_admin:48 hello_key:32:hex'");
});

// Clean addresses: a root redirect (redirect.sh) sends 443 to Traefik's real port, so the browser's
// address has no port while Traefik and setup.sh's local health check keep the real one.
test("clean_urls: public addresses without port, health check keeps Traefik's real port", () => {
  const app = { ...hello, templates: { ...hello.templates, "README.md.tmpl": "U={{public_url}} H={{public_host}}" } };
  const f = buildPackage(app, { ...base, traefik: true, subdomain: "hi", domain: "myhome", clean_urls: true }, SETUP);
  assert.equal(f["hello/README.md"], "U=https://hi.myhome.duckdns.org H=hi.myhome.duckdns.org");
  assert.equal(env(f, "QH_URL"), "'https://hi.myhome.duckdns.org'");
  assert.equal(env(f, "QH_HTTPS_PORT"), "'8443'");
});

test("timers: qh-<id>-*.service/.timer templates go to <id>/systemd/", () => {
  const app = { ...hello, templates: { ...hello.templates, "qh-hello-job.timer": "[Timer]\nOnCalendar=daily\n", "qh-hello-job.service": "[Service]\nExecStart=/usr/bin/true\n" } };
  const f = buildPackage(app, base, SETUP);
  assert.equal(f["hello/systemd/qh-hello-job.timer"], "[Timer]\nOnCalendar=daily\n");
  assert.ok(f["hello/systemd/qh-hello-job.service"]);
  assert.equal(f["hello/config/qh-hello-job.timer"], undefined);
});

test("optional asked secrets are listed for setup.sh", () => {
  const app = { ...hello, secrets: [...hello.secrets, { name: "push", ask: "Push URL (optional)", optional: true }] };
  assert.equal(env(buildPackage(app, base, SETUP), "QH_SECRETS_OPTIONAL"), "'hello_push'");
});

test("backup info in the manifest: volumes (minus skipped) and dumps", () => {
  const app = { ...hello, templates: { ...hello.templates, "hello-data.volume": "[Volume]\nVolumeName=hello-data\n", "hello-cache.volume": "[Volume]\nVolumeName=hello-cache\n" },
    backup: { skip: ["hello-cache"], dumps: [{ file: "hello.sqlite", container: "hello", command: "cat /data/db.sqlite" }] } };
  const f = buildPackage(app, base, SETUP);
  assert.equal(env(f, "QH_VOLUMES"), "'hello-data'");
  assert.equal(env(f, "QH_BACKUP_DUMPS"), "'hello.sqlite|hello|cat /data/db.sqlite'");
});

test("own domain: app route, URL and base_domain use it, with the Cloudflare resolver", () => {
  const f = buildPackage(hello, { ...base, traefik: true, subdomain: "hi", domain: "home.example.com" }, SETUP);
  const route = f["hello/traefik/dynamic/hello.yml"];
  assert.match(route, /Host\(`hi\.home\.example\.com`\)/);
  assert.match(route, /certResolver: cloudflare/);
  // The wildcard, never the app's own name: one certificate for all apps, app names stay out of public CT logs.
  assert.match(route, /domains:\n\s+- main: "\*\.home\.example\.com"/);
  assert.equal(env(f, "QH_URL"), "'https://hi.home.example.com:8443'");
  assert.equal(env(f, "QH_HOSTNAME"), "'hi.home.example.com'");
});

test("secrets with when: only asked or made when that value is on", async () => {
  const app = { ...hello, secrets: [...(hello.secrets ?? []), { name: "only_a", ask: "A?", when: "cloudflare" }] };
  const duck = buildPackage(app, { ...base, traefik: true, subdomain: "hi", domain: "myhome" }, SETUP);
  const cf = buildPackage(app, { ...base, traefik: true, subdomain: "hi", domain: "home.example.com" }, SETUP);
  assert.doesNotMatch(env(duck, "QH_SECRETS_ASK"), /hello_only_a/);
  assert.match(env(cf, "QH_SECRETS_ASK"), /hello_only_a/);
});

test("next: a one-line hint, rendered with the form's values, for setup.sh's last line", () => {
  const app = { ...hello, next: "Make the admin first: {{public_url}}/signup/setup" };
  const t = buildPackage(app, { ...base, traefik: true, subdomain: "hi", domain: "myhome" }, SETUP);
  assert.equal(env(t, "QH_NEXT"), "'Make the admin first: https://hi.myhome.duckdns.org:8443/signup/setup'");
  assert.equal(env(buildPackage(hello, base, SETUP), "QH_NEXT"), "''");
});

test("vaultwarden tells the user how to make the first account", async () => {
  const vw = (await loadCatalog(new URL("../../catalog", import.meta.url).pathname)).find((a) => a.id === "vaultwarden");
  const f = buildPackage(vw, { tz: "UTC", mem: "256m", traefik: true, subdomain: "vault", domain: "myhome" }, SETUP);
  assert.match(f["vaultwarden/quadlethub.env"], /^QH_NEXT=.*First accounts.*README\.md/m);
});

test("the health word reaches setup.sh (empty when the app has none)", () => {
  assert.equal(env(buildPackage(hello, base, SETUP), "QH_HEALTH_EXPECT"), "''");
  const strict = { ...hello, port: { ...hello.port, expect: "Healthy" } };
  assert.equal(env(buildPackage(strict, base, SETUP), "QH_HEALTH_EXPECT"), "'Healthy'");
});
