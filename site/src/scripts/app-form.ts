// Browser side of the app page: live preview and zip download, using the same code CI uses.
import JSZip from 'jszip';
// @ts-expect-error plain JS module shared with Node
import { formModel, collectValues, visibleIn } from '../../../core/form.mjs';
// @ts-expect-error plain JS module shared with Node
import { buildPackage, buildZip } from '../../../core/package.mjs';
import setupSh from '../../../core/setup.sh?raw';
import { vpsFiles } from '../lib/vps-files';

const SAVED_KEY = 'quadlethub-saved';

const form = document.getElementById('app-form') as HTMLFormElement | null;
if (form) init(form);

function loadSaved(): { tz?: string; domain?: string; clean_urls?: boolean } {
  try {
    return JSON.parse(localStorage.getItem(SAVED_KEY) ?? '{}');
  } catch {
    return {};
  }
}

function init(form: HTMLFormElement) {
  const app = JSON.parse(document.getElementById('app-data')!.textContent!);
  const saved = loadSaved();
  const fields = formModel(app, saved);
  const input = (id: string) => document.getElementById(`field-${id}`) as HTMLInputElement | null;

  // Fill browser-side defaults (time zone, remembered DuckDNS name) the static build could not know.
  for (const f of fields) {
    const el = input(f.id);
    if (el && el.type !== 'checkbox' && f.value) el.value = String(f.value);
    // The one remembered checkbox: the clean-addresses choice made once for this machine.
    if (el && el.type === 'checkbox' && f.id === 'clean_urls') el.checked = Boolean(f.value);
  }

  const raw = () => {
    const r: Record<string, string> = {};
    for (const f of fields) {
      const el = input(f.id);
      if (el) r[f.id] = el.type === 'checkbox' ? (el.checked ? 'true' : '') : el.value;
    }
    return r;
  };

  // Which proxy is ticked: Traefik, Pangolin (fields like the subdomain show for either), or none.
  const checked = (id: string) => {
    const el = input(id);
    return el ? el.checked : false;
  };
  const proxyState = () => ({ traefik: checked('traefik'), pangolin: checked('pangolin') });

  const tabs = document.getElementById('preview-tabs')!;
  const body = document.getElementById('preview-body')!;
  let current = '';
  let files: Record<string, string> = {};

  function showFile(name: string) {
    current = name;
    body.textContent = files[name] ?? '';
    for (const b of tabs.querySelectorAll('button')) b.setAttribute('aria-pressed', String(b.dataset.file === name));
  }

  function update(showErrors: boolean) {
    const on = proxyState();
    for (const div of form.querySelectorAll<HTMLElement>('[data-field]')) {
      const f = fields.find((x: any) => x.id === div.dataset.field);
      div.hidden = !visibleIn(f, on);
    }
    const { values, errors } = collectValues(fields, raw());
    for (const f of fields) {
      const msg = document.getElementById(`error-${f.id}`);
      const el = input(f.id);
      const err = showErrors ? (errors[f.id] ?? '') : '';
      if (msg) msg.textContent = err ? `${f.label} ${err}` : '';
      if (el) el.setAttribute('aria-invalid', String(Boolean(err)));
    }
    if (Object.keys(errors).length) {
      // Say what is missing instead of leaving the preview blank (or showing files for old values).
      const missing = fields.filter((f: any) => errors[f.id] && visibleIn(f, on)).map((f: any) => f.label);
      files = {};
      tabs.replaceChildren();
      body.textContent = missing.length ? `Fill in ${missing.join(', ')} to see the files.` : '';
      return null;
    }
    try {
      files = buildPackage(app, values, setupSh, vpsFiles);
    } catch (e) {
      (document.getElementById('form-status') as HTMLElement).textContent = (e as Error).message;
      return null;
    }
    tabs.replaceChildren(
      ...Object.keys(files).map((name) => {
        const b = document.createElement('button');
        b.type = 'button';
        b.dataset.file = name;
        b.textContent = name.slice(app.id.length + 1);
        b.className = 'rounded-md border border-border px-2 py-1 text-xs font-mono text-text-muted hover:text-text-base aria-pressed:bg-primary/15 aria-pressed:text-text-base';
        b.addEventListener('click', () => showFile(name));
        return b;
      }),
    );
    showFile(files[current] !== undefined ? current : (Object.keys(files).find((n) => n.endsWith('/README.md')) ?? Object.keys(files)[0]));
    return values;
  }

  form.addEventListener('input', () => update(false));
  form.addEventListener('submit', async (ev) => {
    ev.preventDefault();
    const status = document.getElementById('form-status')!;
    const values = update(true);
    if (!values) {
      status.textContent = 'Please fix the fields marked above.';
      form.querySelector<HTMLInputElement>('[aria-invalid="true"]')?.focus();
      return;
    }
    localStorage.setItem(SAVED_KEY, JSON.stringify({ ...saved, tz: values.tz, ...(values.domain ? { domain: values.domain } : {}),
      ...(values.clean_urls !== undefined ? { clean_urls: values.clean_urls === true || values.clean_urls === 'true' } : {}) }));
    const data = await buildZip(files, JSZip);
    const a = document.createElement('a');
    a.href = URL.createObjectURL(new Blob([data], { type: 'application/zip' }));
    a.download = `${app.id}.zip`;
    document.body.append(a);
    a.click();
    a.remove();
    setTimeout(() => URL.revokeObjectURL(a.href), 1000);
    status.textContent = `${app.id}.zip downloaded.`;
  });
  update(false);
}
