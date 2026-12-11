import { test } from "node:test";
import assert from "node:assert/strict";
import { changedApps } from "../../tools/changed-apps.mjs";

const ALL = ["hello", "jellyfin", "traefik"];

test("a file under catalog/<id>/ selects that app", () => {
  assert.deepEqual(changedApps(["catalog/jellyfin/jellyfin.container"], ALL), ["jellyfin"]);
});

test("fixture apps are selected like catalog apps", () => {
  assert.deepEqual(changedApps(["tests/fixtures/catalog/hello/app.yaml"], ALL), ["hello"]);
});

test("unrelated files select nothing", () => {
  assert.deepEqual(changedApps(["README.md", "site/src/pages/index.astro", "tests/unit/x.test.mjs"], ALL), []);
});

test("ids are unique and sorted", () => {
  assert.deepEqual(changedApps(["catalog/jellyfin/a", "catalog/hello/b", "catalog/jellyfin/c"], ALL), ["hello", "jellyfin"]);
});

for (const trigger of ["core/setup.sh", "core/render.mjs", "catalog/traefik/traefik.container", "tests/install/run-app.sh"]) {
  test(`${trigger} selects every app`, () => {
    assert.deepEqual(changedApps([trigger], ALL), ALL);
  });
}

test("a deleted app that no longer exists is not selected", () => {
  assert.deepEqual(changedApps(["catalog/gone/app.yaml"], ALL), []);
});

test("install matrix: one entry per arch and mode; traefik and port-less apps only plain", async () => {
  const { installMatrix } = await import("../../tools/changed-apps.mjs");
  const apps = [
    { id: "hello", arch: ["amd64", "arm64"], port: { host: 1 } },
    { id: "traefik", arch: ["amd64"], port: { host: 2 } },
    { id: "worker", arch: ["amd64"] },
    { id: "vault", arch: ["amd64"], port: { host: 3 }, requires_https: true },
  ];
  assert.deepEqual(installMatrix(apps), [
    { app: "hello", arch: "amd64", mode: "plain" }, { app: "hello", arch: "amd64", mode: "traefik" },
    { app: "hello", arch: "arm64", mode: "plain" }, { app: "hello", arch: "arm64", mode: "traefik" },
    { app: "traefik", arch: "amd64", mode: "plain" },
    { app: "worker", arch: "amd64", mode: "plain" },
    // requires_https: the plain install is refused by design, so only the Traefik mode is tested.
    { app: "vault", arch: "amd64", mode: "traefik" },
  ]);
});

// Behind Pangolin is one engine path for every app: the hello fixture tests it (amd64), not every app
// a third time. A change to the Newt entry can break that path, so it selects everything.
test("install matrix: the hello fixture also runs in pangolin mode (amd64 only)", async () => {
  const { installMatrix } = await import("../../tools/changed-apps.mjs");
  const m = installMatrix([{ id: "hello", fixture: true, arch: ["amd64", "arm64"], port: { host: 1 } },
    { id: "app", arch: ["amd64"], port: { host: 2 } }]);
  assert.deepEqual(m.filter((e) => e.mode === "pangolin"), [{ app: "hello", arch: "amd64", mode: "pangolin" }]);
});

test("a Newt entry change selects every app", () => {
  assert.deepEqual(changedApps(["catalog/newt/newt.container"], ALL), ALL);
});
