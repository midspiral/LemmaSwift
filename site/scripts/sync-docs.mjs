// Render selected repository Markdown as site pages without moving or editing the sources.
// Sources may live at the repo root or under Docs/. Link resolution therefore happens while each
// file still has its original path: surfaced docs become site routes and every other repository
// target becomes an absolute GitHub link.

import { existsSync, mkdirSync, readFileSync, rmSync, statSync, writeFileSync } from "node:fs"
import { dirname, join, posix } from "node:path"
import { fileURLToPath } from "node:url"

const here = dirname(fileURLToPath(import.meta.url))
const ROOT = join(here, "..", "..")
const OUT = join(here, "..", "src", "content", "docs")
const GH = "https://github.com/midspiral/LemmaSwift"
const BRANCH = "main"

// `title` overrides the source H1 when a shorter reader-facing label is useful.
const DOCS = [
  { src: "README.md", out: "project-overview.md", route: "/project-overview/", title: "Project overview" },
  { src: "Docs/SUBSET.md", out: "subset.md", route: "/subset/" },
  { src: "Docs/ANNOTATIONS.md", out: "annotations.md", route: "/annotations/" },
  {
    src: "Docs/SEMANTIC_TRANSLATION.md",
    out: "semantic-translation.md",
    route: "/semantic-translation/",
  },
  { src: "Docs/DIAGNOSTICS.md", out: "diagnostics.md", route: "/diagnostics/" },
  {
    src: "Docs/CODEBASE_MAP.md",
    out: "codebase-map.md",
    route: "/codebase-map/",
    title: "Toolchain architecture",
  },
  { src: "DESIGN.md", out: "design.md", route: "/design/" },
  {
    src: "DESIGN_SWIFT_CHECKED.md",
    out: "design/swift-checked.md",
    route: "/design/swift-checked/",
  },
  {
    src: "DESIGN_GENERIC_FREE_FUNCTIONS.md",
    out: "design/generic-free-functions.md",
    route: "/design/generic-free-functions/",
  },
  {
    src: "DESIGN_SWIFT_GENERICS.md",
    out: "design/swift-generics.md",
    route: "/design/swift-generics/",
  },
  {
    src: "DESIGN_SWIFT_HASHABLE.md",
    out: "design/swift-hashable.md",
    route: "/design/swift-hashable/",
  },
  {
    src: "DESIGN_SWIFT_STRINGS.md",
    out: "design/swift-strings.md",
    route: "/design/swift-strings/",
  },
  { src: "GEN.md", out: "generation.md", route: "/generation/", title: "Generation roadmap" },
  {
    src: "Docs/TALKTIMER_PAIN_POINTS.md",
    out: "case-studies/talk-timer.md",
    route: "/case-studies/talk-timer/",
  },
  {
    src: "Docs/DOCUMENTATION_DRIFT.md",
    out: "project/documentation-drift.md",
    route: "/project/documentation-drift/",
  },
]

const ROUTES = new Map(DOCS.map(({ src, route }) => [src, route]))
const LINK_NAMES = new Map([
  ["/project-overview/", "Project overview"],
  ["/subset/", "Verified Swift subset"],
  ["/annotations/", "Annotations and contract language"],
  ["/semantic-translation/", "Semantic translation"],
  ["/diagnostics/", "Diagnostic output"],
  ["/codebase-map/", "Toolchain architecture"],
  ["/design/", "Design rationale"],
  ["/design/swift-checked/", "Swift-checked integer model"],
  ["/design/generic-free-functions/", "Generic free functions"],
  ["/design/swift-generics/", "Generic verification roadmap"],
  ["/design/swift-hashable/", "Hashable and keyed collections"],
  ["/design/swift-strings/", "String verification"],
  ["/generation/", "Generation roadmap"],
  ["/case-studies/talk-timer/", "Talk Timer findings"],
  ["/project/documentation-drift/", "Documentation drift audit"],
])

// Temporary render-only compatibility for stale canonical links already catalogued in
// Docs/DOCUMENTATION_DRIFT.md. Remove these entries when DRIFT-011 is repaired at the source.
const REPO_LINK_REDIRECTS = new Map([
  [
    "toolchain/Sources/LemmaSwiftCompiler/Hashing/SourceDigest.swift",
    "toolchain/Sources/LemmaSwiftHashing/SourceDigest.swift",
  ],
])

function titleAndBody(markdown) {
  const lines = markdown.split("\n")
  for (let index = 0; index < lines.length; index++) {
    const match = lines[index].match(/^#\s+(.+?)\s*$/)
    if (match) {
      let start = index + 1
      while (start < lines.length && lines[start].trim() === "") start++
      return { title: match[1], body: lines.slice(start).join("\n") }
    }
    if (lines[index].trim() !== "") break
  }
  return { title: "LemmaSwift", body: markdown }
}

const REPO_LINK = /\]\((?!https?:|mailto:|tel:|#|\/)([^)\s]+)\)/g
const ROUTED_BARE_LINK = /\[((?:Docs\/)?[A-Za-z0-9_]+\.md)\]\((\/[^)]+)\)/g
const broken = []
let redirected = 0

function rewriteLinks(sourcePath, markdown) {
  const links = markdown.replace(REPO_LINK, (match, raw) => {
    const hash = raw.indexOf("#")
    const rawPath = hash === -1 ? raw : raw.slice(0, hash)
    const anchor = hash === -1 ? "" : raw.slice(hash)
    let resolved = posix.normalize(posix.join(posix.dirname(sourcePath), rawPath))
    const replacement = REPO_LINK_REDIRECTS.get(resolved)
    if (replacement) {
      resolved = replacement
      redirected++
    }

    const route = ROUTES.get(resolved)
    if (route) return `](${route}${anchor})`

    const absolute = join(ROOT, resolved)
    if (!existsSync(absolute)) {
      broken.push(`${sourcePath} → ${rawPath}`)
      return match
    }
    const kind = statSync(absolute).isDirectory() ? "tree" : "blob"
    return `](${GH}/${kind}/${BRANCH}/${resolved}${anchor})`
  })
  const namedLinks = links.replace(ROUTED_BARE_LINK, (match, _label, href) => {
    const name = LINK_NAMES.get(href.split("#")[0])
    return name ? `[${name}](${href})` : match
  })
  // Expressive Code does not bundle a Dafny grammar. Its fallback is plain text, so make that
  // fallback explicit and keep production builds free of one warning per Dafny example.
  return namedLinks.replace(/^```dafny\s*$/gm, "```text")
}

const escapeTitle = (value) => value.replace(/\\/g, "\\\\").replace(/"/g, '\\"')

for (const doc of DOCS) rmSync(join(OUT, doc.out), { force: true })
mkdirSync(OUT, { recursive: true })

for (const doc of DOCS) {
  const raw = readFileSync(join(ROOT, doc.src), "utf8")
  const { title, body } = titleAndBody(raw)
  const rewritten = rewriteLinks(doc.src, body)
  const target = join(OUT, doc.out)
  mkdirSync(dirname(target), { recursive: true })
  writeFileSync(target, `---\ntitle: "${escapeTitle(doc.title ?? title)}"\n---\n\n${rewritten}`)
}

if (redirected) {
  console.warn(`[sync-docs] redirected ${redirected} catalogued stale repository link(s)`)
}

if (broken.length) {
  const message =
    `[sync-docs] ${broken.length} broken repository link(s):\n  ${broken.join("\n  ")}`
  if (process.env.CI) throw new Error(message)
  console.warn(`${message}\n(warning only; this fails the build in CI)`)
}

console.log(`synced ${DOCS.length} docs → site/src/content/docs/`)
