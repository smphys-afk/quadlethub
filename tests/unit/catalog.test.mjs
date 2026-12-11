import { test } from "node:test";
import assert from "node:assert/strict";
import { cp, mkdtemp, readFile, writeFile, rm } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { loadCatalog, validateApp, buildCatalogJson, securityFacts } from "../../tools/catalog.mjs";

const FIX = new URL("../fixtures/catalog", import.meta.url).pathname;

async function mutated(edit) {
  const dir = await mkdtemp(join(tmpdir(), "qh-cat-"));
  await cp(join(FIX, "hello"), join(dir, "hello"), { recursive: true });
  await edit(dir);
  const apps = await loadCatalog(dir);
  return { dir, apps, errors: validateApp(apps[0], apps) };
}
const edit = (file, from, to) => async (dir) => {
  const p = join(dir, "hello", file);
  await writeFile(p, (await readFile(p, "utf8")).replace(from, to));
};

test("hello fixture is valid", async () => {
  const apps = await loadCatalog(FIX);
  assert.equal(apps.length, 1);
  assert.deepEqual(validateApp(apps[0], apps), []);
  assert.ok(apps[0].templates["hello.container"]);
  assert.equal(apps[0].templates["app.yaml"], undefined);
});

const cases = [
  ["image without digest", edit("hello.container", /@sha256:[0-9a-f]+/, ""), /pinned/],
  ["Pull= line", edit("hello.container", "ReadOnly=true", "ReadOnly=true\nPull=always"), /Pull=/],
  ["bare PublishPort", edit("hello.container", "{{^traefik}}\nPublishPort={{port}}:8080\n{{/traefik}}", "PublishPort={{port}}:8080"), /PublishPort outside/],
  ["unknown variable", edit("hello.container", "TZ={{tz}}", "TZ={{foo}}"), /unknown variable 'foo'/],
  ["missing DropCapability", edit("hello.container", "DropCapability=ALL\n", ""), /DropCapability=ALL/],
  ["id differs from folder", edit("app.yaml", "id: hello", "id: other"), /folder/],
  ["bad category", edit("app.yaml", "category: Infrastructure", "category: Stuff"), /category/],
  ["unknown key", edit("app.yaml", "hidden: true", "hidden: true\ncolour: red"), /unknown key 'colour'/],
  // crun cannot create a secret's mount point in a read-only rootfs (seen with crun 1.31).
  ["SELinux off by key", edit("hello.container", "ReadOnly=true", "ReadOnly=true\nSecurityLabelDisable=true"), /SELinux must stay on/],
  ["SELinux off by PodmanArgs", edit("hello.container", "ReadOnly=true", "ReadOnly=true\nPodmanArgs=--security-opt label=disable"), /SELinux must stay on/],
  ["privileged", edit("hello.container", "ReadOnly=true", "ReadOnly=true\nPodmanArgs=--privileged"), /--privileged is not allowed/],
  ["SELinux off: yes", edit("hello.container", "ReadOnly=true", "ReadOnly=true\nSecurityLabelDisable=yes"), /SELinux must stay on/],
  ["SELinux off: spaces round =", edit("hello.container", "ReadOnly=true", "ReadOnly=true\nSecurityLabelDisable = true"), /SELinux must stay on/],
  ["SELinux unconfined type", edit("hello.container", "ReadOnly=true", "ReadOnly=true\nSecurityLabelType=spc_t"), /SELinux must stay on/],
  ["SELinux unconfined by PodmanArgs", edit("hello.container", "ReadOnly=true", "ReadOnly=true\nPodmanArgs=--security-opt label=type:spc_t"), /SELinux must stay on/],
  ["privileged on a continuation line", edit("hello.container", "ReadOnly=true", "ReadOnly=true\nPodmanArgs=--init \\\n  --privileged"), /--privileged is not allowed/],
  ["cap-add in PodmanArgs", edit("hello.container", "ReadOnly=true", "ReadOnly=true\nPodmanArgs=--cap-add=SYS_ADMIN"), /AddCapability=/],
  ["AddCapability=ALL", edit("hello.container", "ReadOnly=true", "ReadOnly=true\nAddCapability=ALL"), /not allowed/],
  ["AddCapability SYS_ADMIN", edit("hello.container", "ReadOnly=true", "ReadOnly=true\nAddCapability=CAP_SYS_ADMIN"), /not allowed/],
  ["host network by key", edit("hello.container", "ReadOnly=true", "ReadOnly=true\nNetwork=host"), /host's network/],
  ["host network with options", edit("hello.container", "ReadOnly=true", "ReadOnly=true\nNetwork = host:foo"), /host's network/],
  ["host PID by PodmanArgs", edit("hello.container", "ReadOnly=true", "ReadOnly=true\nPodmanArgs=--pid=host"), /host's pid/],
  ["host IPC by PodmanArgs, space form", edit("hello.container", "ReadOnly=true", "ReadOnly=true\nPodmanArgs=--init --ipc host"), /host's ipc/],
  ["host network by PodmanArgs --net", edit("hello.container", "ReadOnly=true", "ReadOnly=true\nPodmanArgs=--net=host"), /host's network/],
  ["host UTS by key", edit("hello.container", "ReadOnly=true", "ReadOnly=true\nPodmanArgs=--uts=host"), /host's uts/],
  ["host user namespace by key", edit("hello.container", "ReadOnly=true", "ReadOnly=true\nUserNS=host"), /host's userns/],
  ["host user namespace by PodmanArgs", edit("hello.container", "ReadOnly=true", "ReadOnly=true\nPodmanArgs=--userns=host"), /host's userns/],
  ["host cgroup namespace", edit("hello.container", "ReadOnly=true", "ReadOnly=true\nPodmanArgs=--cgroupns=host"), /host's cgroupns/],
  ["joining a namespace by path", edit("hello.container", "ReadOnly=true", "ReadOnly=true\nNetwork=ns:/proc/1/ns/net"), /host's network/],
  ["host network in a .pod file", async (dir) => { await writeFile(join(dir, "hello", "hello.pod"), "[Pod]\nNetwork=host\n"); }, /hello.pod: .*host's network/],
  ["next with an unknown variable", edit("app.yaml", "hidden: true", "hidden: true\nnext: \"open {{nope}}\""), /next: unknown variable 'nope'/],
  ["timer not named qh-<id>-", async (dir) => { await writeFile(join(dir, "hello", "backup.timer"), "[Timer]\nOnCalendar=daily\n"); }, /must be named qh-hello-/],
  ["unpinned Image= in a script", async (dir) => { await writeFile(join(dir, "hello", "job.sh.tmpl"), "Image=docker.io/restic/restic:0.20.0\n"); }, /pinned/],
  ["unknown health", edit("app.yaml", "health: http", "health: maybe"), /health 'maybe'/],
  ["file secret on read-only rootfs", edit("hello.container", "Secret=hello_admin,type=env,target=HELLO_ADMIN", "Secret=hello_admin"), /hello_admin.*\/run\/secrets.*Tmpfs=\/run\/secrets/],
  ["file secret with absolute target", edit("hello.container", "Secret=hello_admin,type=env,target=HELLO_ADMIN", "Secret=hello_admin,target=/etc/hello/key"), /\/etc\/hello.*Tmpfs=\/etc\/hello/],
  ["file secret under a read-only volume", edit("hello.container", "Secret=hello_admin,type=env,target=HELLO_ADMIN", "Volume=hello-conf.volume:/conf:ro\nSecret=hello_admin,target=/conf/key"), /\/conf/],
];
const fine = [
  ["UserNS=keep-id and a private network", edit("hello.container", "ReadOnly=true", "ReadOnly=true\nUserNS=keep-id\nNetwork=hello.network\nPodmanArgs=--userns=keep-id --network=hello.network")],
  ["file secret with Tmpfs=/run/secrets", edit("hello.container", "Secret=hello_admin,type=env,target=HELLO_ADMIN", "Tmpfs=/run/secrets\nSecret=hello_admin")],
  ["file secret under a writable volume", edit("hello.container", "Secret=hello_admin,type=env,target=HELLO_ADMIN", "Volume=hello-conf.volume:/conf:U\nSecret=hello_admin,target=/conf/key")],
  ["file secret when ReadOnly is off", edit("hello.container", "ReadOnly=true\n", "# ReadOnly off: test\n").bind(null), "Secret=hello_admin,type=env,target=HELLO_ADMIN"],
];
for (const [name, fn, extra] of fine) {
  test(`accepts: ${name}`, async () => {
    const { dir, errors } = await mutated(async (d) => {
      await fn(d);
      if (extra) await edit("hello.container", extra, "Secret=hello_admin")(d);
    });
    await rm(dir, { recursive: true });
    assert.ok(!errors.some((e) => /mount point|host's/.test(e)), JSON.stringify(errors));
  });
}
for (const [name, fn, re] of cases) {
  test(`rejects: ${name}`, async () => {
    const { dir, errors } = await mutated(fn);
    await rm(dir, { recursive: true });
    assert.ok(errors.some((e) => re.test(e)), `${re} not in ${JSON.stringify(errors)}`);
  });
}

test("duplicate host port across apps", async () => {
  const dir = await mkdtemp(join(tmpdir(), "qh-cat-"));
  await cp(join(FIX, "hello"), join(dir, "hello"), { recursive: true });
  await cp(join(FIX, "hello"), join(dir, "hello2"), { recursive: true });
  const p = join(dir, "hello2", "app.yaml");
  await writeFile(p, (await readFile(p, "utf8")).replace("id: hello", "id: hello2"));
  const apps = await loadCatalog(dir);
  const errors = validateApp(apps.find((a) => a.id === "hello2"), apps);
  await rm(dir, { recursive: true });
  assert.ok(errors.some((e) => /port 8999 used by hello/.test(e)), JSON.stringify(errors));
});

test("hidden apps are left out of catalog.json", async () => {
  const json = buildCatalogJson(await loadCatalog(FIX));
  assert.equal(json.version, 1);
  assert.deepEqual(json.apps, []);
  assert.equal(buildCatalogJson(await loadCatalog(FIX), { includeHidden: true }).apps[0].id, "hello");
});

// Extra ports (not HTTP, e.g. DNS) stay published behind Traefik; only those may sit outside {{^traefik}}.
const withExtra = (port) => async (dir) => {
  await edit("app.yaml", "extra_ports: []", `extra_ports:\n  - {host: ${port}, proto: udp}`)(dir);
  await edit("hello.container", "ReadOnly=true", "ReadOnly=true\nPublishPort=5300:53/udp")(dir);
};
test("accepts: bare PublishPort for a listed extra port", async () => {
  const { dir, errors } = await mutated(withExtra(5300));
  await rm(dir, { recursive: true });
  assert.ok(!errors.some((e) => /PublishPort/.test(e)), JSON.stringify(errors));
});
test("rejects: bare PublishPort for a port not in extra_ports", async () => {
  const { dir, errors } = await mutated(withExtra(5301));
  await rm(dir, { recursive: true });
  assert.ok(errors.some((e) => /PublishPort outside/.test(e)), JSON.stringify(errors));
});

test("member ports count for clashes, and <member>_url is a known variable", async () => {
  const { dir, apps } = await mutated(async (d) => {
    await edit("app.yaml", "members: []", "members:\n  - {id: alpha, name: Alpha, port: {host: 7001, container: 7000}}")(d);
    await edit("README.md.tmpl", /$/, "\n{{alpha_url}}\n")(d);
  });
  const other = { ...apps[0], id: "other", port: { host: 7001, container: 80 }, members: [], templates: {} };
  const errs = validateApp(apps[0], [apps[0], other]);
  await rm(dir, { recursive: true });
  assert.ok(errs.some((e) => /port 7001 used by other/.test(e)), JSON.stringify(errs));
  assert.ok(!errs.some((e) => /alpha_url/.test(e)), JSON.stringify(errs));
});

test("rejects: unknown secret charset", async () => {
  const { dir, errors } = await mutated(edit("app.yaml", /generate: 48\}/, "generate: 48, charset: base99}"));
  await rm(dir, { recursive: true });
  assert.ok(errors.some((e) => /charset/.test(e)), JSON.stringify(errors));
});

const REAL = new URL("../../catalog", import.meta.url).pathname;
test("securityFacts on the real catalog", async () => {
  // As the Why page counts them: listed apps only (site/scripts/generate-catalog.mjs).
  const f = securityFacts((await loadCatalog(REAL)).filter((a) => !a.hidden));
  assert.equal(f.apps, 27);   // 25 apps + Backups + Disk heartbeat (no container) (its nightly container is a podman run: see /why and test_backup.sh)
  assert.equal(f.containers, 42);
  assert.equal(f.dropAll, 42);
  assert.equal(f.noNewPrivileges, 42);
  assert.equal(f.readOnly + f.readOnlyOff.length, 42);
  assert.deepEqual(f.addedCaps, [{ app: "adguard-home", cap: "NET_BIND_SERVICE" }, { app: "pangolin", cap: "NET_ADMIN" }]);
});
test("securityFacts reports ReadOnly off, does not count it", async () => {
  const { dir, apps } = await mutated(edit("hello.container", "ReadOnly=true\n", "# ReadOnly off: needs to write\n"));
  await rm(dir, { recursive: true });
  const f = securityFacts(apps);
  assert.equal(f.readOnly, 0);
  assert.deepEqual(f.readOnlyOff, [{ app: "hello", file: "hello.container" }]);
});
test("accepts: --privileged=false is not privileged", async () => {
  const { dir, errors } = await mutated(edit("hello.container", "ReadOnly=true", "ReadOnly=true\nPodmanArgs=--privileged=false"));
  await rm(dir, { recursive: true });
  assert.ok(!errors.some((e) => /privileged/.test(e)), JSON.stringify(errors));
});
test("accepts: health check with a config check.sh", async () => {
  const { dir, errors } = await mutated(async (d) => {
    await edit("app.yaml", "health: http", "health: check")(d);
    await writeFile(join(d, "hello", "check.sh.tmpl"), "exit 0\n");
  });
  await rm(dir, { recursive: true });
  assert.ok(!errors.some((e) => /health/.test(e)), JSON.stringify(errors));
});

// Backups: a Postgres database is only backed up as a dump; its live files are skipped.
const pgUnit = (img) => `[Container]\nContainerName=hello-db\nImage=${img}\nVolume=hello-db.volume:/var/lib/postgresql:U\nReadOnly=true\nDropCapability=ALL\nNoNewPrivileges=true\n`;
const PG = "docker.io/library/postgres:18.7-alpine3.24@sha256:" + "a".repeat(64);
async function withDb(backup) {
  return mutated(async (d) => {
    await writeFile(join(d, "hello", "hello-db.container"), pgUnit(PG));
    await writeFile(join(d, "hello", "hello-db.volume"), "[Volume]\nVolumeName=hello-db\n");
    if (backup) await edit("app.yaml", "hidden: true", `hidden: true\nbackup: ${backup}`)(d);
  });
}
test("rejects: Postgres container without a dump", async () => {
  const { dir, errors } = await withDb();
  await rm(dir, { recursive: true });
  assert.ok(errors.some((e) => /hello-db.*needs a backup dump/.test(e)), JSON.stringify(errors));
});
test("rejects: Postgres volume not skipped (live database files)", async () => {
  const { dir, errors } = await withDb('{dumps: [{file: hello.pgdump, container: hello-db, command: "pg_dump -U hello -Fc hello"}]}');
  await rm(dir, { recursive: true });
  assert.ok(errors.some((e) => /hello-db.*skip/.test(e)), JSON.stringify(errors));
});
test("accepts: Postgres with a dump and its volume skipped", async () => {
  const { dir, errors } = await withDb('{dumps: [{file: hello.pgdump, container: hello-db, command: "pg_dump -U hello -Fc hello"}], skip: [hello-db]}');
  await rm(dir, { recursive: true });
  assert.ok(!errors.some((e) => /backup|dump|skip/.test(e)), JSON.stringify(errors));
});
test("rejects: a dump naming a container the app does not have", async () => {
  const { dir, errors } = await mutated(edit("app.yaml", "hidden: true", 'hidden: true\nbackup: {dumps: [{file: x.sql, container: nope, command: "true"}]}'));
  await rm(dir, { recursive: true });
  assert.ok(errors.some((e) => /dump x.sql: no container 'nope'/.test(e)), JSON.stringify(errors));
});
test("every real app with a Postgres container has a dump", async () => {
  for (const a of await loadCatalog(REAL)) assert.deepEqual(validateApp(a, []).filter((e) => /backup|dump|skip/.test(e)), [], a.id);
});

// The backup container joins the named Podman network; "host" would put it on the host's network.
test("backup's network field refuses host", async () => {
  const backup = (await loadCatalog(new URL("../../catalog", import.meta.url).pathname)).find((a) => a.id === "backup");
  const re = new RegExp(backup.fields.find((f) => f.id === "network").pattern);
  for (const bad of ["host", "HOST", "none"]) assert.equal(re.test(bad), false, bad);
  for (const ok of ["restic-server", "restic-server.network", "hostnet"]) assert.equal(re.test(ok), true, ok);
});

// port.expect: a word the health page must contain (Jellyfin's temporary startup server answers 200 "Degraded").
test("accepts: port.expect, a word the health page must contain", async () => {
  const { dir, errors } = await mutated(edit("app.yaml", /^port: \{(.*)\}$/m, "port: {$1, expect: Healthy}"));
  await rm(dir, { recursive: true });
  assert.deepEqual(errors, []);
});
test("rejects: port.expect that is empty, multi-line or quoted", async () => {
  for (const bad of ['""', '"a\\nb"', `"it's"`]) {
    const { dir, errors } = await mutated(edit("app.yaml", /^port: \{(.*)\}$/m, `port: {$1, expect: ${bad}}`));
    await rm(dir, { recursive: true });
    assert.ok(errors.some((e) => /port\.expect/.test(e)), `${bad}: ${JSON.stringify(errors)}`);
  }
});
test("Jellyfin is only healthy once its real server answers", async () => {
  const apps = await loadCatalog(new URL("../../catalog", import.meta.url).pathname);
  assert.equal(apps.find((a) => a.id === "jellyfin").port.expect, "Healthy");
});

// The Why page says systemd restarts a failed container and starts it at boot: every unit must keep that true.
test("rejects: a container without a restart policy or boot start", async () => {
  for (const [from, msg] of [[/^Restart=on-failure\n/m, /Restart=/], [/^WantedBy=default.target\n/m, /WantedBy=default\.target/]]) {
    const { dir, errors } = await mutated(edit("hello.container", from, ""));
    await rm(dir, { recursive: true });
    assert.ok(errors.some((e) => msg.test(e)), `${msg}: ${JSON.stringify(errors)}`);
  }
});
