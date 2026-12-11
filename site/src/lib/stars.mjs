// The repository's star count, read once at build time (the Pages workflow sets QH_STARS=1 and rebuilds daily).
// Any failure hides the count: the site must build without network, and visitors' browsers never ask GitHub.
export async function fetchStars({ enabled, fetchImpl = fetch, token, repo = 'smphys-afk/quadlethub', timeoutMs = 5000 } = {}) {
  if (!enabled) return null;
  const ctl = new AbortController();
  const timer = setTimeout(() => ctl.abort(), timeoutMs);
  try {
    const headers = { Accept: 'application/vnd.github+json' };
    if (token) headers.Authorization = `Bearer ${token}`;
    const r = await fetchImpl(`https://api.github.com/repos/${repo}`, { headers, signal: ctl.signal });
    if (!r.ok) return null;
    const n = (await r.json()).stargazers_count;
    return Number.isInteger(n) && n >= 0 ? n : null;
  } catch {
    return null;
  } finally {
    clearTimeout(timer);
  }
}
