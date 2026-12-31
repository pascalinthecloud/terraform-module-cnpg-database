import { defineConfig } from 'astro/config';
import starlight from '@astrojs/starlight';

// GitHub Pages project site, deployed by .github/workflows/docs.yaml
export default defineConfig({
  site: 'https://pascalinthecloud.github.io',
  base: '/terraform-module-cnpg-database',
  integrations: [
    starlight({
      title: 'CNPG Database Module',
      social: [
        {
          icon: 'github',
          label: 'GitHub',
          href: 'https://github.com/pascalinthecloud/terraform-module-cnpg-database',
        },
      ],
      editLink: {
        baseUrl: 'https://github.com/pascalinthecloud/terraform-module-cnpg-database/edit/main/docs/',
      },
      sidebar: [
        { label: 'Getting started', slug: 'getting-started' },
        {
          label: 'Guides',
          items: [
            { slug: 'guides/databases' },
            { slug: 'guides/authentication' },
            { slug: 'guides/cluster' },
            { slug: 'guides/backups' },
            { slug: 'guides/recovery' },
          ],
        },
        {
          label: 'Reference',
          items: [{ slug: 'reference/inputs' }, { slug: 'reference/outputs' }],
        },
        { label: 'Development', slug: 'development' },
      ],
    }),
  ],
});
