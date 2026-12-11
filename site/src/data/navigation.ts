export interface NavItem {
  label: string;
  href: string;
}

// Paths are relative to the site base; render them through url().
export const mainNav: NavItem[] = [
  { label: 'Apps', href: '/apps' },
  { label: 'Docs', href: '/docs' },
  { label: 'Why', href: '/why' },
];

// The setup guide, in reading order.
export const docsNav: NavItem[] = [
  { label: '1. Getting started', href: '/docs/getting-started' },
  { label: '2. Install Podman 5', href: '/docs/install-podman' },
  { label: '3. Rootless basics', href: '/docs/rootless-basics' },
  { label: '4. Moving off Docker', href: '/docs/moving-off-docker' },
  { label: '5. Traefik and HTTPS names', href: '/docs/traefik-duckdns' },
  { label: '6. Updates and backups', href: '/docs/updates-and-backups' },
  { label: '7. Troubleshooting', href: '/docs/troubleshooting' },
  { label: '8. Walkthrough: a whole stack', href: '/docs/walkthrough' },
  { label: '9. A VPS front door (Pangolin)', href: '/docs/vps' },
];

export const REPO_URL = 'https://github.com/smphys-afk/quadlethub';
export const HELMFORGE_URL = 'https://github.com/helmforgedev/site';
