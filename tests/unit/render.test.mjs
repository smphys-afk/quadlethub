import { test } from "node:test";
import assert from "node:assert/strict";
import { render, RenderError, validateValue } from "../../core/render.mjs";

test("substitutes variables", () => {
  assert.equal(render("Port={{port}}", { port: 8100 }), "Port=8100");
});

test("truthy and falsy blocks", () => {
  const t = "{{#traefik}}A\n{{/traefik}}{{^traefik}}B\n{{/traefik}}";
  assert.equal(render(t, { traefik: true }), "A\n");
  assert.equal(render(t, { traefik: false }), "B\n");
});

test("nested blocks", () => {
  assert.equal(render("{{#a}}{{#b}}x{{/b}}{{/a}}", { a: true, b: false }), "");
  assert.equal(render("{{#a}}{{#b}}x{{/b}}{{/a}}", { a: true, b: true }), "x");
});

test("block tag lines leave no blank lines", () => {
  const t = "A\n{{#x}}\nB\n{{/x}}\nC\n";
  assert.equal(render(t, { x: true }), "A\nB\nC\n");
  assert.equal(render(t, { x: false }), "A\nC\n");
});

test("unknown variable throws", () => {
  assert.throws(() => render("{{nope}}", {}), (e) => e instanceof RenderError && /unknown variable 'nope'/.test(e.message));
});

test("unclosed block throws", () => {
  assert.throws(() => render("{{#a}}x", { a: true }), /unclosed block 'a'/);
});

test("mismatched block throws", () => {
  assert.throws(() => render("{{#a}}x{{/b}}", { a: true, b: true }), RenderError);
});

test("values that could inject unit directives are rejected", () => {
  for (const bad of ["a\nExec=/bin/sh", "\u0007", "{{x}}", "a\rb", "x}}"]) {
    assert.equal(validateValue({ id: "x", type: "string" }, bad).ok, false, JSON.stringify(bad));
  }
});

test("port validation", () => {
  const low = validateValue({ id: "port", type: "port" }, "80");
  assert.equal(low.ok, false);
  assert.match(low.error, /1024/);
  assert.match(low.error, /rootless/);
  assert.equal(validateValue({ id: "port", type: "port" }, "65536").ok, false);
  assert.deepEqual(validateValue({ id: "port", type: "port" }, "8100"), { ok: true, value: 8100 });
});

test("path validation", () => {
  const r = validateValue({ id: "p", type: "path" }, "relative/x");
  assert.equal(r.ok, false);
  assert.match(r.error, /absolute/);
  assert.deepEqual(validateValue({ id: "p", type: "path" }, "/mnt/My Movies"), { ok: true, value: "/mnt/My Movies" });
  assert.equal(validateValue({ id: "p", type: "path" }, "/mnt/media/").ok, true);
});

test("path validation refuses every spelling of a whole tree", () => {
  for (const bad of ["/", "/.", "//", "/./", "/home/you/.", "/home/./you", "/mnt//media", "/mnt/..", "/mnt/../etc"]) {
    assert.equal(validateValue({ id: "p", type: "path" }, bad).ok, false, bad);
  }
});

test("mem validation", () => {
  assert.equal(validateValue({ id: "m", type: "mem" }, "512m").ok, true);
  assert.equal(validateValue({ id: "m", type: "mem" }, "2g").ok, true);
  assert.equal(validateValue({ id: "m", type: "mem" }, "512").ok, false);
  assert.equal(validateValue({ id: "m", type: "mem" }, "1t").ok, false);
});

test("tz validation", () => {
  assert.equal(validateValue({ id: "tz", type: "tz" }, "Asia/Kolkata").ok, true);
  assert.equal(validateValue({ id: "tz", type: "tz" }, "UTC").ok, true);
  assert.equal(validateValue({ id: "tz", type: "tz" }, "Mars/Base").ok, false);
});

test("subdomain normalisation", () => {
  assert.deepEqual(validateValue({ id: "d", type: "subdomain" }, "My-Home.duckdns.org"), { ok: true, value: "my-home" });
  assert.equal(validateValue({ id: "d", type: "subdomain" }, "a_b").ok, false);
});

test("required and empty", () => {
  assert.equal(validateValue({ id: "e", type: "string", required: true }, "").ok, false);
  assert.deepEqual(validateValue({ id: "e", type: "string" }, ""), { ok: true, value: "" });
});

test("email and bool", () => {
  assert.equal(validateValue({ id: "e", type: "email" }, "you@example.com").ok, true);
  assert.equal(validateValue({ id: "e", type: "email" }, "nope").ok, false);
  assert.equal(validateValue({ id: "e", type: "email" }, "first.last+qh@example.com").ok, true);
  // The value lands in a systemd Environment= line: % is a specifier, quotes and $ change the value.
  for (const bad of ["x%n@example.com", 'a"b@example.com', "a'b@example.com", "a$b@example.com", "a`b@example.com", "a\\b@example.com"]) {
    assert.equal(validateValue({ id: "e", type: "email" }, bad).ok, false, bad);
  }
  assert.deepEqual(validateValue({ id: "b", type: "bool" }, "true"), { ok: true, value: true });
  assert.deepEqual(validateValue({ id: "b", type: "bool" }, ""), { ok: true, value: false });
});

test("port field with min allows low ports", () => {
  assert.deepEqual(validateValue({ id: "p", type: "port", min: 1 }, "443"), { ok: true, value: 443 });
});

test("path: characters that would change the mount (options, specifiers, quoting) are refused", () => {
  for (const v of ["/a:/etc", "/media,rw", "/a%h", "/a\\b", "/a\"b", "/a'b", "/a$b", "/a`b", "/", "/a/../etc"]) {
    assert.equal(validateValue({ id: "p", type: "path" }, v).ok, false, v);
  }
  assert.equal(validateValue({ id: "p", type: "path" }, "/mnt/My Music_2.0+").ok, true);
});
