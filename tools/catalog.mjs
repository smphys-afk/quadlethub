// Catalog loading and validation (Node only). Each catalog/<id>/ holds app.yaml plus templates.
import { readdir, readFile } from "node:fs/promises";
import { join } from "node:path";
import YAML from "yaml";
import { templateVariables } from "../core/render.mjs";

export const CATEGORIES = ["Media", "Security", "Productivity", "Network", "Monitoring", "Development", "Downloads", "Infrastructure"];
export const ARCHES = ["amd64", "arm64"];
const KEYS = ["id", "name", "description", "category", "upstream", "arch", "service", "port", "extra_ports", "mem",
  "min_ram_mb", "requires_https", "health", "secrets", "fields", "members", "files", "hidden", "backup", "next",
  "vps", "front_door", "alternative_to"];
// vps: needs vps-prep.sh (a VPS-path entry); front_door: the VPS's own public door (publishes its ports itself);
// alternative_to: ids of entries it replaces on its machine (no port clash with them, e.g. pangolin vs traefik).
const OPTIONAL_KEYS = ["backup", "next", "vps", "front_door", "alternative_to"];
const COMMON_VARS = ["tz", "port", "mem", "traefik", "subdomain", "domain", "acme", "app", "https_port", "http_port", "clean_urls", "public_url", "public_host", "base_domain", "cloudflare", "duckdns", "dns_provider"];
const IMAGE = /^Image=[^\s:@]+(?::\d+)?(?:\/[^\s:@]+)*:[^\s@]+@sha256:[0-9a-f]{64}$/;

export async function loadCatalog(dir) {
  const apps = [];
  for (const ent of (await readdir(dir, { withFileTypes: true })).sort((a, b) => a.name.localeCompare(b.name))) {
    if (!ent.isDirectory()) continue;
    const folder = join(dir, ent.name);
    const meta = YAML.parse(await readFile(join(folder, "app.yaml"), "utf8")) ?? {};
    const templates = {};
    for (const f of (await readdir(folder)).sort()) {
      if (f !== "app.yaml") templates[f] = await readFile(join(folder, f), "utf8");
    }
    apps.push({ ...meta, folder: ent.name, templates });
  }
  return apps;
}

function hostPorts(app) {
  const ports = [];
  if (app.port && app.port.host) ports.push(app.port.host);
  for (const p of app.extra_ports ?? []) ports.push(p.host);
  for (const m of app.members ?? []) if (m.port && m.port.host) ports.push(m.port.host);
  return ports;
}

// Lines of a template with the stack of blocks they sit in.
function* linesWithBlocks(text) {
  const stack = [];
  for (const line of text.split("\n")) {
    yield { line, stack: [...stack] };
    for (const m of line.matchAll(/\{\{\s*([#^/])\s*([A-Za-z0-9_-]+)\s*\}\}/g)) {
      if (m[1] === "/") stack.pop();
      else stack.push(m[1] + m[2]);
    }
  }
}

// A read-only container that mounts a secret as a file: crun cannot create the mount point in a
// read-only rootfs (seen with crun 1.31), so the target's directory must be a Tmpfs= or a writable Volume=.
function secretMountErrors(file, text) {
  const lines = text.split("\n").map((l) => l.trim()).filter((l) => l && !l.startsWith("#") && !l.startsWith(";"));
  if (!lines.includes("ReadOnly=true")) return [];
  const writable = new Set(lines.filter((l) => l.startsWith("Tmpfs=")).map((l) => l.slice(6).split(":")[0]));
  for (const l of lines.filter((x) => x.startsWith("Volume="))) {
    const parts = l.slice(7).split(":");
    if (parts.length >= 2 && !(parts[2] ?? "").split(",").includes("ro")) writable.add(parts[1]);
  }
  const errors = [];
  for (const l of lines.filter((x) => x.startsWith("Secret="))) {
    const [name, ...opts] = l.slice(7).split(",");
    const o = Object.fromEntries(opts.filter((x) => x.includes("=")).map((x) => [x.slice(0, x.indexOf("=")), x.slice(x.indexOf("=") + 1)]));
    if ((o.type ?? "mount") === "env") continue;
    let tgt = o.target ?? name;
    if (!tgt.startsWith("/")) tgt = `/run/secrets/${tgt}`;
    const dir = tgt.replace(/\/+$/, "").replace(/\/[^/]*$/, "") || "/";
    if (!writable.has(dir)) {
      errors.push(`${file}: Secret ${name} -> ${tgt}, but ${dir} is neither a Tmpfs= nor a writable Volume= `
        + `(add Tmpfs=${dir}): a read-only container cannot create the mount point`);
    }
  }
  return errors;
}

// The Why page says "(checked)" for these, so they must hold for every spelling Quadlet accepts:
// spaces round "=", yes/1/on booleans, backslash-continued lines.
function unitKeys(text) {
  return text.replace(/\\\r?\n/g, " ").split(/\r?\n/).map((l) => /^\s*([A-Za-z]+)\s*=\s*(.*?)\s*$/.exec(l)).filter(Boolean).map((m) => [m[1], m[2]]);
}
const TRUE = /^(true|yes|1|on)$/i;
const BAD_CAPS = new Set(["ALL", "SYS_ADMIN"]);
function privilegeErrors(file, text) {
  const errors = [];
  const selinux = `${file}: SELinux must stay on (no SecurityLabelDisable, label=disable or spc_t)`;
  for (const [k, v] of unitKeys(text)) {
    if (k === "SecurityLabelDisable" && TRUE.test(v)) errors.push(selinux);
    if (k === "SecurityLabelType" && /spc_t/.test(v)) errors.push(selinux);
    if (k === "PodmanArgs" && /label[=:](disable|type:spc_t)/.test(v)) errors.push(selinux);
    if (k === "PodmanArgs" && /--privileged(?!=false)(?:=true)?(?=\s|$)/.test(v)) errors.push(`${file}: --privileged is not allowed`);
    if (k === "PodmanArgs" && /--cap-add/.test(v)) errors.push(`${file}: add capabilities with AddCapability=, not --cap-add (the site counts them)`);
    if (k === "AddCapability") for (const c of v.split(/\s+/)) if (BAD_CAPS.has(c.toUpperCase().replace(/^CAP_/, ""))) errors.push(`${file}: AddCapability=${c} is not allowed`);
  }
  errors.push(...hostNamespaceErrors(file, text));
  return [...new Set(errors)];
}

// Every container keeps its own namespaces: sharing the host's (or joining one by path) would let it
// see the host's localhost services, processes or users. Joining another container's (container:x) is fine.
const NS_FLAG = /--(network|net|pid|ipc|uts|userns|cgroupns)(?:=|\s+)['"]?(host|ns:)/g;
function hostNamespaceErrors(file, text) {
  const errors = [];
  const bad = (ns) => errors.push(`${file}: must not share the host's ${ns} namespace (no host or ns: modes)`);
  for (const [k, v] of unitKeys(text)) {
    if (k === "Network" && /^(host(:|$)|ns:)/i.test(v)) bad("network");
    if (k === "UserNS" && /^(host$|ns:)/i.test(v)) bad("userns");
    if (k === "PodmanArgs") for (const m of v.matchAll(NS_FLAG)) bad(m[1] === "net" ? "network" : m[1]);
  }
  return errors;
}

export function validateApp(app, all) {
  const errors = [];
  const id = app.id;
  for (const k of Object.keys(app)) if (!KEYS.includes(k) && k !== "folder" && k !== "templates") errors.push(`unknown key '${k}'`);
  for (const k of KEYS) if (!(k in app) && !OPTIONAL_KEYS.includes(k)) errors.push(`missing key '${k}'`);
  if (!/^[a-z0-9-]+$/.test(id ?? "")) errors.push(`id '${id}' must match ^[a-z0-9-]+$`);
  if (id !== app.folder) errors.push(`id '${id}' differs from folder '${app.folder}'`);
  if (!CATEGORIES.includes(app.category)) errors.push(`category '${app.category}' is not one of ${CATEGORIES.join(", ")}`);
  if (!Array.isArray(app.arch) || app.arch.length === 0 || app.arch.some((a) => !ARCHES.includes(a))) errors.push(`arch must list some of ${ARCHES.join(", ")}`);
  if (!["http", "container", "active", "check"].includes(app.health)) errors.push(`health '${app.health}' must be http, container, active or check`);
  if (app.health === "check" && !app.templates?.["check.sh.tmpl"]) errors.push("health check needs a check.sh.tmpl");
  if (app.health === "http" && !app.port) errors.push("health http needs a port");
  // A word the health page must contain, for apps whose startup page already answers 200 (Jellyfin: "Degraded").
  if (app.port && "expect" in app.port) {
    const x = app.port.expect;
    if (typeof x !== "string" || !/^[A-Za-z0-9 _.:-]+$/.test(x)) errors.push("port.expect must be one line of letters, digits, spaces or _.:- (no quotes)");
    if (app.health !== "http") errors.push("port.expect needs health http");
  }
  for (const k of ["vps", "front_door"]) if (k in app && typeof app[k] !== "boolean") errors.push(`${k} must be true or false`);
  if (app.front_door && app.vps !== true) errors.push("front_door needs vps: true (only a VPS entry is its own public door)");
  if ("alternative_to" in app && (!Array.isArray(app.alternative_to) || app.alternative_to.some((a) => !/^[a-z0-9-]+$/.test(a)))) errors.push("alternative_to must list app ids");
  for (const p of app.extra_ports ?? []) if (p.proto !== undefined && !["tcp", "udp"].includes(p.proto)) errors.push(`extra_ports ${p.host}: proto must be tcp or udp`);
  if (!/^[1-9]\d*[mg]$/.test(app.mem ?? "")) errors.push(`mem '${app.mem}' must look like 256m`);
  for (const s of app.secrets ?? []) {
    if (!/^[a-z0-9_]+$/.test(s.name ?? "")) errors.push(`secret name '${s.name}' must match ^[a-z0-9_]+$`);
    if (!s.generate === !s.ask) errors.push(`secret '${s.name}' needs exactly one of generate or ask`);
    if (s.charset !== undefined && !["alnum", "hex"].includes(s.charset)) errors.push(`secret '${s.name}': charset must be alnum or hex`);
    if (s.optional && !s.ask) errors.push(`secret '${s.name}': only asked secrets can be optional`);
    if (s.when !== undefined && !/^[a-z0-9_]+$/.test(s.when)) errors.push(`secret '${s.name}': when must name a value`);
  }

  errors.push(...backupErrors(app));
  if (app.next !== undefined && (typeof app.next !== "string" || !app.next.trim() || app.next.includes("\n"))) errors.push("next must be one line of text");
  const allowed = new Set([...COMMON_VARS, ...(app.fields ?? []).map((f) => f.id), ...(app.members ?? []).map((m) => m.id),
    ...(app.members ?? []).filter((m) => m.port).map((m) => `${m.id}_url`)]);
  for (const v of templateVariables(app.next ?? "")) if (!allowed.has(v)) errors.push(`next: unknown variable '${v}'`);
  for (const [file, text] of Object.entries(app.templates ?? {})) {
    for (const v of templateVariables(text)) if (!allowed.has(v)) errors.push(`${file}: unknown variable '${v}'`);
    // Timers and their jobs are systemd user units; the name keeps them apart from every other app's.
    if (/\.(service|timer)$/.test(file) && !file.startsWith(`qh-${id}-`)) errors.push(`${file}: a timer or job must be named qh-${id}-<name>.${file.split(".").pop()}`);
    // Scripts that run a container (backups) pin its image like units do; Renovate updates both.
    if (file.endsWith(".pod")) errors.push(...privilegeErrors(file, text));
    if (!file.endsWith(".container")) {
      for (const line of text.split("\n")) if (line.startsWith("Image=") && !IMAGE.test(line)) errors.push(`${file}: image must be pinned as name:tag@sha256:<digest> (${line})`);
      continue;
    }
    let ro = false, drop = false, nnp = false;
    for (const { line, stack } of linesWithBlocks(text)) {
      if (line.startsWith("Image=") && !IMAGE.test(line)) errors.push(`${file}: image must be pinned as name:tag@sha256:<digest> (${line})`);
      if (/^Pull=/.test(line)) errors.push(`${file}: Pull= must never be set`);
      // Web ports go through Traefik when it is on; extra ports (DNS and other non-HTTP) are always published.
      const pub = /^PublishPort=(?:[^:]*:)?(\d+):/.exec(line);
      const extra = pub && (app.extra_ports ?? []).some((p) => String(p.host) === pub[1]);
      if (/^PublishPort=/.test(line) && !stack.includes("^traefik") && id !== "traefik" && !app.front_door && !extra) errors.push(`${file}: PublishPort outside a {{^traefik}} block`);
      if (/^ReadOnly=true$/.test(line) || /^# ReadOnly off:/.test(line)) ro = true;
      if (line === "DropCapability=ALL") drop = true;
      if (line === "NoNewPrivileges=true") nnp = true;
    }
    if (!ro) errors.push(`${file}: needs ReadOnly=true (or a '# ReadOnly off: <why>' comment)`);
    errors.push(...secretMountErrors(file, text));
    errors.push(...privilegeErrors(file, text));
    if (!drop) errors.push(`${file}: needs DropCapability=ALL`);
    if (!nnp) errors.push(`${file}: needs NoNewPrivileges=true`);
    // The Why page promises both: systemd restarts a failed container, and starts it at boot.
    if (!/^Restart=(on-failure|always)$/m.test(text)) errors.push(`${file}: needs Restart=on-failure (or always)`);
    if (!/^WantedBy=default\.target$/m.test(text)) errors.push(`${file}: needs WantedBy=default.target (start at boot)`);
  }

  for (const other of all) {
    if (other === app) continue;
    if (other.id === id) errors.push(`duplicate id '${id}'`);
    // Alternatives never run on the same machine (Pangolin brings its own Traefik on a VPS).
    if ((app.alternative_to ?? []).includes(other.id) || (other.alternative_to ?? []).includes(id)) continue;
    for (const p of hostPorts(app)) if (hostPorts(other).includes(p)) errors.push(`port ${p} used by ${other.id}`);
  }
  return errors;
}

// Backups (catalog/backup): every volume is copied, every database is dumped. A Postgres container's live
// files are useless in a backup, so it needs a dump and its volume must be skipped.
function backupErrors(app) {
  const errors = [];
  const b = app.backup ?? {};
  const t = app.templates ?? {};
  const containers = {};
  for (const [file, text] of Object.entries(t)) {
    if (!file.endsWith(".container")) continue;
    const name = /^ContainerName=(.+)$/m.exec(text)?.[1].trim();
    if (name) containers[name] = text;
  }
  const volumeName = (unit) => /^VolumeName=(.+)$/m.exec(t[unit] ?? "")?.[1].trim();
  const volumes = new Set(Object.keys(t).filter((f) => f.endsWith(".volume")).map(volumeName).filter(Boolean));
  const dumps = b.dumps ?? [];
  for (const d of dumps) {
    if (!/^[A-Za-z0-9._-]+$/.test(d.file ?? "")) errors.push(`backup dump file '${d.file}' must be a plain file name`);
    if (!containers[d.container]) errors.push(`backup dump ${d.file}: no container '${d.container}' in this app`);
    if (typeof d.command !== "string" || !d.command.trim() || d.command.includes("\n")) errors.push(`backup dump ${d.file}: command must be one line`);
  }
  for (const v of b.skip ?? []) if (!volumes.has(v)) errors.push(`backup skip '${v}': no such volume in this app`);
  for (const [name, text] of Object.entries(containers)) {
    if (!/^Image=\S*postgres[:@]/m.test(text)) continue;
    if (!dumps.some((d) => d.container === name)) errors.push(`${name} (Postgres) needs a backup dump (backup.dumps), e.g. pg_dump -Fc`);
    for (const m of text.matchAll(/^Volume=([^:]+\.volume):/gm)) {
      const v = volumeName(m[1]);
      if (v && !(b.skip ?? []).includes(v)) errors.push(`${name}: volume ${v} holds live database files; add it to backup.skip (the dump is the backup)`);
    }
  }
  return errors;
}

// What the "Why QuadletHub" page says about hardening, counted from the unit templates (never typed by hand).
export function securityFacts(apps) {
  const f = { apps: apps.length, containers: 0, readOnly: 0, readOnlyOff: [], dropAll: 0, noNewPrivileges: 0, addedCaps: [] };
  for (const app of apps) {
    for (const [file, text] of Object.entries(app.templates ?? {})) {
      if (!file.endsWith(".container")) continue;
      const lines = Array.from(linesWithBlocks(text), (l) => l.line);
      f.containers++;
      if (lines.includes("ReadOnly=true")) f.readOnly++;
      else if (lines.some((l) => l.startsWith("# ReadOnly off:"))) f.readOnlyOff.push({ app: app.id, file });
      if (lines.includes("DropCapability=ALL")) f.dropAll++;
      if (lines.includes("NoNewPrivileges=true")) f.noNewPrivileges++;
      for (const [k, v] of unitKeys(text)) if (k === "AddCapability") for (const cap of v.split(/\s+/).filter(Boolean)) f.addedCaps.push({ app: app.id, cap });
    }
  }
  return f;
}

export function buildCatalogJson(apps, { includeHidden = false } = {}) {
  return {
    version: 1,
    apps: apps.filter((a) => includeHidden || !a.hidden).map(({ folder, ...rest }) => rest),
  };
}
