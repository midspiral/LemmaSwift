# LemmaSwift website

The LemmaSwift documentation site — Astro + Starlight.

## Canonical docs stay in the repository

Edit the canonical Markdown at the repository root or under `Docs/`. The site does not keep a
second hand-maintained copy. `scripts/sync-docs.mjs`, run automatically before development and
production builds, copies the selected documents into Starlight's content directory, derives each
page title from its first H1, resolves links relative to the source document, and rewrites links
between surfaced documents to their site routes.

Links into the removed `toolchain/` tree use the single historical revision declared
in the sync script. Other missing repository targets fail the site build in CI.

Generated pages under `src/content/docs/` are git-ignored. The homepage, installation guide,
workflow overview, CLI reference, and first tutorial are site-owned pages and remain tracked.
Keep these guides and `public/llms.txt` aligned with `tools/src/`, `tools/Package.swift`, and
`.github/workflows/ci.yml`. Design and historical pages are separate from the current usage
reference; do not infer frontend support from an old design or a backend-only model.

### Surfacing another repository document

Update these three tables:

1. `scripts/sync-docs.mjs` → `DOCS`, to select the source file and output route.
2. `astro.config.mjs` → `sidebar`, to expose the page in navigation.
3. `scripts/sync-docs.mjs` → `LINK_NAMES`, so lazy links whose visible label is a Markdown filename get
   a reader-facing name.

The sync script derives its route map from `DOCS`; a separate route table cannot drift.

## Develop

```sh
npm install
npm run dev        # http://localhost:4321
npm run build      # static site → dist/
```

## CI

Pushes to `main` and pull requests run `.github/workflows/site.yml`, which builds the site and
validates its links. Publishing is not configured. `public/CNAME` records the intended custom
domain, `docs.lemmaswift.org`; hosting and DNS require separate setup.
