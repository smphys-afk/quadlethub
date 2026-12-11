// App + form values -> the files of the download (and of CI's install test). Browser and Node.
import { render, RenderError, validateValue } from "./render.mjs";

const UNIT = /\.(container|network|volume|pod|kube|build|image)$/;
// What a VPS entry's zip carries besides its own files: the one-time root step and what it installs.
export const VPS_FILES = ["vps-prep.sh", "redirect.sh", "vps/fail2ban-pangolin-filter.conf", "vps/fail2ban-pangolin-jail.conf"];

// The fields every app's form has, before the app's own fields and members.
export function commonFields(app, traefik, pangolin = false) {
  const f = [{ id: "tz", type: "tz", required: true }, { id: "mem", type: "mem", required: true }, { id: "traefik", type: "bool" },
    { id: "pangolin", type: "bool" }];
  if (app.port && !traefik && !pangolin) f.push({ id: "port", type: "port", required: true });
  if (pangolin) f.push({ id: "subdomain", type: "subdomain", required: true }, { id: "domain", type: "domain", required: true });
  if (traefik) {
    f.push({ id: "subdomain", type: "subdomain", required: true }, { id: "domain", type: "domain", required: true },
      // The port Traefik answers HTTPS on; 443 is fine when the user lowered the unprivileged port start.
      { id: "https_port", type: "port", min: 1 },
      // Clean addresses: redirect.sh sends 443 to Traefik's real port, so URLs carry no port.
      { id: "clean_urls", type: "bool" });
  }
  return f;
}

function collect(app, values) {
  const flag = (k) => validateValue({ type: "bool" }, values[k] === true ? "true" : values[k]).value === true;
  const traefik = flag("traefik"), pangolin = flag("pangolin");
  if (traefik && pangolin) throw new RenderError("choose Traefik or Pangolin, not both");
  const fields = [...commonFields(app, traefik, pangolin), ...(app.fields ?? []),
    ...(app.members ?? []).map((m) => ({ id: m.id, type: "bool" }))];
  const vars = { app: app.id, acme: values.acme !== false, https_port: 8443, http_port: 8000, clean_urls: false, port: app.port?.host ?? "",
    subdomain: "", domain: "" };
  const errors = [];
  for (const field of fields) {
    let raw = values[field.id];
    if (raw === undefined && field.default !== undefined) raw = field.default;
    if (raw === undefined && app.members?.some((m) => m.id === field.id)) raw = app.members.find((m) => m.id === field.id).default ?? true;
    if (typeof raw === "boolean") raw = String(raw);
    if (raw === undefined && (field.id === "https_port" || field.id === "clean_urls")) continue;
    const r = validateValue(field, raw);
    if (r.ok) {
      if (r.value !== "" || vars[field.id] === undefined) vars[field.id] = r.value;
    } else errors.push(`${field.id}: ${r.error}`);
  }
  if (errors.length) throw new RenderError(`invalid values:\n${errors.join("\n")}`);
  // Where names live: a DuckDNS name, or your own domain (it has a dot) whose DNS is on Cloudflare.
  vars.cloudflare = vars.domain.includes(".");
  vars.duckdns = Boolean(vars.domain) && !vars.cloudflare;
  vars.dns_provider = vars.cloudflare ? "cloudflare" : "duckdns";
  vars.base_domain = vars.cloudflare ? vars.domain : vars.domain ? `${vars.domain}.duckdns.org` : "";
  // Behind Pangolin is "behind a proxy" for the templates ({{#traefik}}: no published port, the proxy joins
  // the app's network); vars.via says which proxy. Pangolin serves https://<subdomain>.<domain>, no port.
  vars.via = vars.pangolin ? "pangolin" : vars.traefik ? "traefik" : "";
  if (vars.pangolin) Object.assign(vars, { traefik: true, clean_urls: true, https_port: 443 });
  if (app.vps && vars.traefik) throw new RenderError(`${app.name} is a VPS entry: it is its own front door, not behind the home Traefik`);
  if (app.requires_https && !vars.traefik) {
    throw new RenderError(`${app.name} needs HTTPS (browsers require it for its logins), so it must run behind Traefik or Pangolin`);
  }
  // The exact origin the browser will show (no ":443"), for apps that bind passkeys or links to it.
  vars.public_url = vars.traefik ? httpsUrl(vars) : "";
  vars.public_host = vars.public_url.replace(/^https:\/\//, "");
  // Pod members with a web page of their own: behind Traefik each answers at <member>.<base_domain>.
  for (const m of app.members ?? []) {
    if (m.port) vars[`${m.id}_url`] = vars.traefik ? httpsUrl({ ...vars, subdomain: m.id }) : "";
  }
  return vars;
}

const q = (v) => `'${String(v).replace(/'/g, "'\\''")}'`;

function hostname(vars) {
  return `${vars.subdomain}.${vars.base_domain}`;
}

function httpsUrl(vars) {
  return `https://${hostname(vars)}${vars.clean_urls || Number(vars.https_port) === 443 ? "" : `:${vars.https_port}`}`;
}

function route(app, vars) {
  // Ask for the wildcard, not the app's own name: Traefik then keeps one certificate for every app (the entry
  // point's domains do not apply to a router with its own tls), and app names stay out of public CT logs.
  const tls = vars.acme ? `\n        certResolver: ${vars.dns_provider}\n        domains:\n          - main: "*.${vars.base_domain}"` : " {}";
  // The app itself, then each checked pod member with a web page of its own (same pod, its own port).
  const entries = [{ name: app.id, host: hostname(vars), port: app.port.container },
    ...(app.members ?? []).filter((m) => m.port && vars[m.id])
      .map((m) => ({ name: `${app.id}-${m.id}`, host: hostname({ ...vars, subdomain: m.id }), port: m.port.container }))];
  const routers = entries.map((e) => `    ${e.name}:
      rule: Host(\`${e.host}\`)
      entryPoints: [websecure]
      service: ${e.name}
      tls:${tls}
`).join("");
  const services = entries.map((e) => `    ${e.name}:
      loadBalancer:
        servers:
          - url: http://${app.service}:${e.port}
`).join("");
  return `# Traefik route for ${app.name}, written by QuadletHub.
http:
  routers:
${routers}  services:
${services}`;
}

// This app's private resources (it, and each checked pod member with a web page), as lines under
// "private-resources:" in Newt's blueprint (setup.sh joins every app's into one file). No "sites": a
// blueprint applied by a site belongs to that site. Who may use them: roles/users in the dashboard.
function blueprint(app, vars) {
  const entries = [{ key: app.id, name: app.name, host: hostname(vars), port: app.port.container },
    ...(app.members ?? []).filter((m) => m.port && vars[m.id])
      .map((m) => ({ key: `${app.id}-${m.id}`, name: m.name ?? m.id, host: hostname({ ...vars, subdomain: m.id }), port: m.port.container }))];
  return entries.map((e) => `  ${e.key}:
    name: ${JSON.stringify(e.name)}
    mode: http
    destination: ${app.service}
    destination-port: ${e.port}
    full-domain: ${e.host}
    ssl: true
    scheme: http
`).join("");
}

function envFile(app, vars, out = {}) {
  // Backups: the volumes this download installs (minus the app's skip list) and its database dumps.
  const skip = new Set(app.backup?.skip ?? []);
  const volumes = Object.entries(out).filter(([n]) => n.endsWith(".volume"))
    .map(([, body]) => /^VolumeName=(.+)$/m.exec(body)?.[1].trim()).filter((v) => v && !skip.has(v));
  // A secret with "when" belongs to this download only when that value is on (e.g. the Cloudflare token).
  const secrets = (app.secrets ?? []).filter((s) => !s.when || vars[s.when]);
  const gen = secrets.filter((s) => s.generate);
  const ask = secrets.filter((s) => s.ask);
  const sname = (s) => `${app.id}_${s.name}`;
  let url = "";
  if (vars.traefik && app.port) url = httpsUrl(vars);
  else if (app.port) url = `http://__HOST__:${vars.port}`;
  const lines = {
    QH_APP: app.id,
    QH_NAME: app.name,
    QH_SERVICE: app.service,
    QH_PORT: vars.traefik ? "" : vars.port,
    QH_EXTRA_PORTS: [...(app.extra_ports ?? []).map((p) => `${p.host}/${p.proto ?? "tcp"}`),
      // Checked pod members publish their own web ports when Traefik is off.
      ...(vars.traefik ? [] : (app.members ?? []).filter((m) => m.port && vars[m.id]).map((m) => `${m.port.host}/tcp`)),
      // The Traefik entry's own ports are form values, so setup.sh checks the ones chosen.
      ...(app.id === "traefik" ? [`${vars.http_port}/tcp`, `${vars.https_port}/tcp`] : [])].join(" "),
    QH_HEALTH: app.health,
    QH_HEALTH_PATH: app.port?.path ?? "/",
    QH_HEALTH_EXPECT: app.port?.expect ?? "",
    QH_URL: url,
    QH_TRAEFIK: vars.via === "traefik" ? "1" : "0",
    // Behind Pangolin: Newt joins the app's network, a blueprint makes it a private resource.
    QH_PANGOLIN: vars.via === "pangolin" ? "1" : "0",
    // A VPS entry installs only after vps-prep.sh ran for the user installing it.
    QH_VPS: app.vps ? "1" : "0",
    QH_HOSTNAME: vars.via === "traefik" ? hostname(vars) : "",
    QH_HTTPS_PORT: vars.via === "traefik" ? vars.https_port : "",
    QH_SECRETS_GEN: gen.map((s) => `${sname(s)}:${s.generate}${s.charset === "hex" ? ":hex" : ""}`).join(" "),
    QH_SECRETS_ASK: ask.map(sname).join(" "),
    QH_SECRETS_OPTIONAL: ask.filter((s) => s.optional).map(sname).join(" "),
    QH_MIN_RAM_MB: app.min_ram_mb ?? 0,
    // One-line hint setup.sh prints last (e.g. where the first admin is made).
    QH_NEXT: app.next ? render(app.next, vars) : "",
    // For Homepage's QuadletHub group: it joins the app's network and checks the app there directly.
    QH_DESCRIPTION: app.description ?? "",
    QH_MONITOR: app.port ? `http://${app.service}:${app.port.container}${app.port.path ?? "/"}` : "",
  };
  // Shell variable names cannot hold "-" (app ids can): setup.sh looks them up with "_" instead.
  lines.QH_VOLUMES = volumes.join(" ");
  lines.QH_BACKUP_DUMPS = (app.backup?.dumps ?? []).filter((d) => Object.values(out).some((b) => b.includes(`ContainerName=${d.container}\n`)))
    .map((d) => `${d.file}|${d.container}|${d.command}`).join("\n");
  for (const s of ask) lines[`QH_PROMPT_${sname(s).replace(/-/g, "_")}`] = s.ask;
  return "# Written by QuadletHub; read by setup.sh.\n" + Object.entries(lines).map(([k, v]) => `${k}=${q(v)}`).join("\n") + "\n";
}

// vpsFiles: VPS_FILES name -> content (the site and render-cli read them from core/); only VPS entries use it.
export function buildPackage(app, values, setupSh, vpsFiles = {}) {
  const vars = collect(app, values);
  const id = app.id;
  const skip = new Set((app.files ?? []).filter((f) => f.when && !vars[f.when]).map((f) => f.path));
  const out = {};
  for (const [name, text] of Object.entries(app.templates)) {
    if (skip.has(name)) continue;
    const body = render(text, vars);
    if (name === "README.md.tmpl") out[`${id}/README.md`] = body;
    else if (UNIT.test(name)) out[`${id}/units/${name}`] = body;
    else if (/^qh-.+\.(service|timer)$/.test(name)) out[`${id}/systemd/${name}`] = body;
    else out[`${id}/config/${name.replace(/\.tmpl$/, "")}`] = body;
  }
  if (vars.via === "traefik" && app.port) {
    out[`${id}/traefik/traefik.container.d/${id}.conf`] = `[Container]\nNetwork=${id}.network\n`;
    out[`${id}/traefik/dynamic/${id}.yml`] = route(app, vars);
  }
  if (vars.via === "pangolin" && app.port) {
    out[`${id}/newt/newt.container.d/${id}.conf`] = `[Container]\nNetwork=${id}.network\n`;
    out[`${id}/newt/blueprints/${id}.yaml`] = blueprint(app, vars);
  }
  if (app.vps) {
    for (const f of VPS_FILES) {
      if (typeof vpsFiles[f] !== "string") throw new RenderError(`internal: ${f} is missing from this VPS download`);
      out[`${id}/${f}`] = vpsFiles[f];
    }
  }
  out[`${id}/quadlethub.env`] = envFile(app, vars, out);
  out[`${id}/setup.sh`] = setupSh;
  return out;
}

export async function buildZip(files, JSZip) {
  const zip = new JSZip();
  for (const [path, content] of Object.entries(files)) {
    zip.file(path, content, { unixPermissions: path.endsWith(".sh") ? 0o755 : 0o644 });
  }
  return zip.generateAsync({ type: "uint8array", platform: "UNIX" });
}
