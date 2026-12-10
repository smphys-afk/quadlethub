// @ts-check
import { defineConfig, fontProviders } from 'astro/config';
import tailwindcss from '@tailwindcss/vite';
import sitemap from '@astrojs/sitemap';
import mdx from '@astrojs/mdx';

// https://astro.build/config
export default defineConfig({
  site: 'https://smphys-afk.github.io',
  base: '/quadlethub',
  trailingSlash: 'never',
  devToolbar: { enabled: false },
  vite: {
    plugins: [tailwindcss()],
    // The site imports the shared render/package code from ../core.
    server: { fs: { allow: ['..'] } },
  },
  integrations: [mdx(), sitemap()],
  fonts: [
    { provider: fontProviders.google(), name: 'Outfit', cssVariable: '--font-outfit' },
    { provider: fontProviders.google(), name: 'Inter', cssVariable: '--font-inter' },
    { provider: fontProviders.google(), name: 'JetBrains Mono', cssVariable: '--font-jetbrains-mono' },
  ],
});
