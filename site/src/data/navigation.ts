export interface NavItem {
  label: string;
  href: string;
}

// Paths are relative to the site base; render them through url().
export const mainNav: NavItem[] = [
  { label: 'Apps', href: '/apps' },
  { label: 'Docs', href: '/docs' },
];

export const REPO_URL = 'https://github.com/smphys-afk/quadlethub';
export const HELMFORGE_URL = 'https://github.com/helmforgedev/site';
