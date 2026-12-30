# LemmaSwift website

The landing page at `/` and the Starlight documentation at `/docs/` share one Astro build.
GitHub Pages serves both at `docs.lemmaswift.org`.

Edit `src/pages/index.astro` for the landing page and `src/styles/custom.css` for
the shared light and dark colors. For the social preview, capture the top of
the light homepage at 1200 × 630 after a release and save it to `public/screenshot.jpeg`.

## Canonical docs stay in the repository

Edit the canonical Markdown at the repository root or under `Docs/`. The site does not keep a
second hand-maintained copy. `scripts/sync-docs.mjs`, run automatically before development and
production builds, copies the selected documents into Starlight's content directory, derives each
page title from its first H1, resolves links relative to the source document, and rewrites links
between surfaced documents to their site routes.

Missing repository targets fail the site build in CI.

Generated pages under `src/content/docs/` are git-ignored. The documentation intro, installation guide,
workflow overview, CLI reference, and tutorials are site-owned pages and remain tracked.
Keep these guides and `public/llms.txt` aligned with `tools/src/`, `tools/Package.swift`, and
`.github/workflows/ci.yml`. Publish implemented behavior, supported commands, and tested
limits. Design proposals remain in the repository rather than in the usage guide.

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

## CI & Deploy

Pushes to `main`, pull requests, and manual dispatches run `.github/workflows/site.yml`, which
builds the site and validates its links. Runs on `main` (pushes and manual dispatches) also upload
`site/dist` and deploy to GitHub Pages (`docs.lemmaswift.org`, configured via `public/CNAME`).
