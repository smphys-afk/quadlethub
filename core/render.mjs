// QuadletHub template engine and form-value validation.
// Shared by the browser (form -> zip) and Node (CI, tools), so both produce identical files.
// No dependencies, no eval.

export class RenderError extends Error {
  constructor(message) {
    super(message);
    this.name = "RenderError";
  }
}

const TAG = /\{\{\s*([#^/]?)\s*([A-Za-z0-9_-]+)\s*\}\}/g;
// A line holding nothing but one block tag disappears with its newline.
const STANDALONE = /^[ \t]*(\{\{\s*[#^/]\s*[A-Za-z0-9_-]+\s*\}\})[ \t]*\r?\n/gm;

function parse(template) {
  const src = template.replace(STANDALONE, "$1");
  const root = { children: [] };
  const stack = [root];
  let last = 0;
  for (const m of src.matchAll(TAG)) {
    const text = src.slice(last, m.index);
    if (text.includes("{{") || text.includes("}}")) throw new RenderError(`malformed tag near '${text.slice(-30)}'`);
    if (text) stack.at(-1).children.push({ text });
    const [, kind, name] = m;
    if (kind === "#" || kind === "^") {
      const node = { block: name, inverted: kind === "^", children: [] };
      stack.at(-1).children.push(node);
      stack.push(node);
    } else if (kind === "/") {
      const open = stack.pop();
      if (open === root || open.block !== name) {
        throw new RenderError(`closing '${name}' does not match ${open === root ? "any open block" : `open block '${open.block}'`}`);
      }
    } else {
      stack.at(-1).children.push({ name });
    }
    last = m.index + m[0].length;
  }
  const rest = src.slice(last);
  if (rest.includes("{{") || rest.includes("}}")) throw new RenderError(`malformed tag near '${rest.slice(0, 30)}'`);
  if (rest) stack.at(-1).children.push({ text: rest });
  if (stack.length > 1) throw new RenderError(`unclosed block '${stack.at(-1).block}'`);
  return root;
}

function lookup(vars, name) {
  if (!Object.prototype.hasOwnProperty.call(vars, name)) throw new RenderError(`unknown variable '${name}'`);
  return vars[name];
}

function emit(node, vars) {
  let out = "";
  for (const c of node.children) {
    if (c.text !== undefined) out += c.text;
    else if (c.name !== undefined) out += String(lookup(vars, c.name));
    else {
      const on = Boolean(lookup(vars, c.block));
      if (on !== c.inverted) out += emit(c, vars);
    }
  }
  return out;
}

export function render(template, vars) {
  return emit(parse(template), vars);
}

// Every variable and block name a template uses (for the catalog validator).
export function templateVariables(template) {
  const names = new Set();
  for (const m of template.replace(STANDALONE, "$1").matchAll(TAG)) names.add(m[2]);
  return names;
}

const UNSAFE = /[\x00-\x1f\x7f]|\{\{|\}\}/;

// Intl knows aliases (Asia/Kolkata) that supportedValuesOf() leaves out, so ask it directly.
function isTimeZone(v) {
  try {
    new Intl.DateTimeFormat("en", { timeZone: v });
    return /^[A-Za-z_]+(\/[A-Za-z0-9_+-]+)*$/.test(v);
  } catch {
    return false;
  }
}

const fail = (error) => ({ ok: false, error });

export function validateValue(field, raw) {
  const v = raw === undefined || raw === null ? "" : String(raw).trim();
  if (UNSAFE.test(v)) return fail("contains a line break, control character or '{{' / '}}', which is not allowed");
  if (field.type === "bool") {
    if (["", "false", "0", "off", "no"].includes(v.toLowerCase())) return { ok: true, value: false };
    if (["true", "1", "on", "yes"].includes(v.toLowerCase())) return { ok: true, value: true };
    return fail("must be true or false");
  }
  if (v === "") return field.required ? fail("is required") : { ok: true, value: "" };
  switch (field.type) {
    case "port": {
      if (!/^\d+$/.test(v)) return fail("must be a number");
      const n = Number(v);
      if (n < (field.min ?? 1024)) return fail("ports below 1024 need root; rootless Podman can only use 1024-65535");
      if (n < 1) return fail("must be at least 1");
      if (n > 65535) return fail("must be at most 65535");
      return { ok: true, value: n };
    }
    case "path":
      if (!v.startsWith("/")) return fail("must be an absolute path (starting with /)");
      // ":" and "," would add mount options, "%" is a systemd specifier; quotes, "$", "\\" and "`" have no
      // place in a folder name we mount. "/" itself and ".." would hand over far more than one folder.
      if (/[:,%\\"'$`]/.test(v)) return fail("may not contain : , % \\ \" ' $ or `; rename the folder or pick another");
      // "/", "/.", "//" or a "." / ".." step all name a bigger tree than the folder shown: one folder, plainly.
      if (v === "/" || v.replace(/\/$/, "").split("/").slice(1).some((p) => p === "" || p === "." || p === ".."))
        return fail("must be a folder below /, written plainly (no '.', '..' or '//')");
      return { ok: true, value: v };
    case "mem":
      if (!/^[1-9]\d*[mg]$/.test(v)) return fail("must be a size like 256m or 2g");
      return { ok: true, value: v };
    case "tz":
      if (!isTimeZone(v)) return fail("is not a known time zone (example: Europe/Berlin)");
      return { ok: true, value: v };
    case "subdomain": {
      const s = v.toLowerCase().replace(/\.duckdns\.org\.?$/, "");
      if (!/^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?$/.test(s)) return fail("may only use letters, digits and '-'");
      return { ok: true, value: s };
    }
    // A DuckDNS name ("myhome", also pasted as myhome.duckdns.org) or your own domain on Cloudflare
    // ("home.example.com"): a dot means your own domain.
    case "domain": {
      let s = v.toLowerCase().replace(/\.$/, "");
      const duck = s.endsWith(".duckdns.org");
      if (duck) s = s.slice(0, -".duckdns.org".length);
      const label = /^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?$/;
      const labels = s.split(".");
      if ((duck && labels.length !== 1) || s.length > 200 || labels.some((l) => !label.test(l))
        || (labels.length > 1 && !/^[a-z][a-z0-9-]*$/.test(labels.at(-1)))) {
        return fail("must be a DuckDNS name (myhome) or your own domain (home.example.com)");
      }
      return { ok: true, value: s };
    }
    case "email":
      // It lands in systemd Environment= lines: no %, quotes, $, ` or \\ (they would change the value).
      if (!/^[A-Za-z0-9._+-]+@[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)+$/.test(v)) return fail("is not an email address");
      return { ok: true, value: v };
    case "string":
    case undefined:
      if (field.pattern && !new RegExp(field.pattern).test(v)) return fail(`must match ${field.pattern}`);
      return { ok: true, value: v };
    default:
      return fail(`unknown field type '${field.type}'`);
  }
}
