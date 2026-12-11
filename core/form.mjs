// The download form: which fields an app's page shows, and turning what the user typed into values
// for buildPackage. Browser and Node (tests).
import { validateValue } from "./render.mjs";

export const HTTPS_NOTE = "This app needs HTTPS (browsers require it for logins/passkeys), so it runs behind Traefik or Pangolin";

function browserTz() {
  try {
    return Intl.DateTimeFormat().resolvedOptions().timeZone || "UTC";
  } catch {
    return "UTC";
  }
}

const str = (v) => (v === undefined || v === null ? "" : String(v));

// Field: {id, label, type, value, required?, disabled?, note?, help?, min?, pattern?, show?}
// show: "traefik" = only with Traefik on, "!traefik" = only with it off; "proxy" = with Traefik or Pangolin
// on, "!proxy" = with neither (the app's own port).
export function formModel(app, saved = {}) {
  const own = new Map((app.fields ?? []).map((f) => [f.id, f]));
  const isEntry = app.id === "traefik";
  const common = [{ id: "tz", label: "Time zone", type: "tz", required: true, value: saved.tz || browserTz(),
    help: "for logs and schedules, e.g. Europe/Berlin" }];
  if (app.port) {
    common.push({ id: "port", label: "Port", type: "port", required: true, value: str(app.port.host), show: "!proxy",
      help: "open the app at http://<this machine>:<port>" });
  }
  common.push({ id: "mem", label: "Memory limit", type: "mem", required: true, value: str(app.mem), help: "like 256m or 2g" });
  // A VPS entry is its own front door: no home Traefik.
  if (!isEntry && app.port && !app.vps) {
    const forced = Boolean(app.requires_https);
    common.push(
      { id: "traefik", label: "Use Traefik (HTTPS with your domain)", type: "bool", value: forced,
        ...(forced ? { note: HTTPS_NOTE } : {}) },
      { id: "pangolin", label: "Behind Pangolin (private: your devices through the Pangolin client)", type: "bool", value: false,
        help: "needs the Newt entry on this machine; no port is opened" },
      { id: "subdomain", label: "Subdomain", type: "subdomain", required: true, value: app.id, show: "proxy",
        help: "the app's name in https://<subdomain>.<your domain>" },
      { id: "domain", label: "Domain", type: "domain", required: true, value: saved.domain || "", show: "proxy",
        help: "as in the Traefik or Pangolin entry: your DuckDNS name (myhome) or own domain (home.example.com)" },
      { id: "https_port", label: "Traefik HTTPS port", type: "port", min: 1, value: "8443", show: "traefik",
        help: "the HTTPS port you chose for Traefik" },
      { id: "clean_urls", label: "Clean addresses (no :8443): I ran redirect.sh", type: "bool", value: Boolean(saved.clean_urls),
        show: "traefik", help: "see the guide, 'Clean addresses'" },
    );
  }
  // An app may define a common field itself (the Traefik entry's domain): its definition wins, in the common slot.
  const fields = common.map((c) => (own.has(c.id) ? withValue(own.get(c.id), savedFor(saved, c.id)) : c));
  const seen = new Set(fields.map((f) => f.id));
  for (const f of app.fields ?? []) if (!seen.has(f.id)) fields.push(withValue(f, savedFor(saved, f.id)));
  for (const m of app.members ?? []) {
    fields.push({ id: m.id, label: m.name ? `Include ${m.name}` : m.id, type: "bool", value: m.default ?? true,
      help: m.description });
  }
  return fields;
}

// Values the form remembers between apps (the domain, the clean-addresses choice).
function savedFor(saved, id) {
  return id === "domain" ? saved.domain : id === "clean_urls" ? saved.clean_urls : undefined;
}

function withValue(f, saved) {
  return { label: f.id, ...f, value: f.type === "bool" ? Boolean(saved ?? f.default) : str(saved || f.default) };
}

// state: {traefik, pangolin}, or (older callers) true/false for Traefik alone.
function visible(f, state) {
  const { traefik = false, pangolin = false } = typeof state === "object" && state ? state : { traefik: Boolean(state) };
  const proxy = traefik || pangolin;
  switch (f.show) {
    case undefined: case "": return true;
    case "traefik": return traefik;
    case "!traefik": return !traefik;
    case "proxy": return proxy;
    case "!proxy": return !proxy;
    default: return true;
  }
}

// raw: what the inputs hold (checkboxes "true" or ""). Hidden fields are skipped.
export function collectValues(fields, raw) {
  const on = (id) => {
    const t = fields.find((f) => f.id === id);
    return t ? (t.disabled ? t.value === true : validateValue({ type: "bool" }, raw[id]).value === true) : false;
  };
  const state = { traefik: on("traefik"), pangolin: on("pangolin") };
  const values = {};
  const errors = {};
  for (const f of fields) {
    if (!visible(f, state)) continue;
    if (f.id === "traefik" || f.id === "pangolin") {
      values[f.id] = state[f.id];
      continue;
    }
    const r = validateValue(f, raw[f.id]);
    if (!r.ok) errors[f.id] = r.error;
    else if (!(r.value === "" && !f.required)) values[f.id] = r.value;
  }
  return { values, errors };
}

export function visibleIn(f, state) {
  return visible(f, state);
}
