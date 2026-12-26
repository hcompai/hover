# Hover docs site

The [Mintlify](https://mintlify.com) site for Hover: `docs.json` holds the navigation and theme, each page is an `.mdx`
file. It is drawn from the README and `docs/`, which stay the Markdown read on GitHub: change both.

```bash
cd mintlify
npx mint dev            # preview on http://localhost:3000
npx mint validate       # the build and docs.json
npx mint broken-links   # internal links
```

To publish, connect the repository in the [Mintlify dashboard](https://dashboard.mintlify.com) with `mintlify` as the
docs path: each push to the default branch deploys.
