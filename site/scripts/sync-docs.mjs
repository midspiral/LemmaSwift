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
  {
    src: "Docs/GET_STARTED.md",
    out: "get-started.md",
    route: "/get-started/",
  },
  { src: "Docs/SUBSET.md", out: "subset.md", route: "/subset/" },
  { src: "Docs/ANNOTATIONS.md", out: "annotations.md", route: "/annotations/" },
  {
    src: "Docs/SEMANTICS.md",
    out: "semantics.md",
    route: "/semantics/",
    title: "Semantics & trust model",
  },
  {
    src: "Docs/ARCHITECTURE.md",
    out: "architecture.md",
    route: "/architecture/",
    title: "Architecture",
  },
  {
    src: "Docs/DESIGN.md",
    out: "design.md",
    route: "/design/",
    title: "Design",
  },
]

const ROUTES = new Map(DOCS.map(({ src, route }) => [src, route]))
const LINK_NAMES = new Map([
  ["/project-overview/", "Project overview"],
  ["/get-started/", "Get Started"],
  ["/subset/", "Verified Swift subset"],
  ["/annotations/", "Annotations and contract language"],
  ["/semantics/", "Semantics & trust model"],
  ["/architecture/", "Architecture"],
  ["/design/", "Design"],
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

const ROUTED_BARE_LINK = /\[`?((?:Docs\/)?[A-Za-z0-9_]+\.md)`?\]\((\/[^)]+)\)/g
const FENCE_OPEN = /^ {0,3}(`{3,}|~{3,})(.*)$/
const INLINE_CODE_OR_LINK = /(`+)([\s\S]*?)\1|\[((?:`+[^`]*`+|\\.|[^\]])*)\]\(([^)\s]+)\)/g
const broken = []

function rewriteNonFencedChunk(sourcePath, chunk) {
  const rewritten = chunk.replace(INLINE_CODE_OR_LINK, (match, ticks, _code, label, raw) => {
    if (ticks) return match
    if (/^(?:https?:|mailto:|tel:|#|\/)/.test(raw)) return match

    const hash = raw.indexOf("#")
    const rawPath = hash === -1 ? raw : raw.slice(0, hash)
    const anchor = hash === -1 ? "" : raw.slice(hash)
    const resolved = posix.normalize(posix.join(posix.dirname(sourcePath), rawPath))

    const route = ROUTES.get(resolved)
    if (route) return `[${label}](${route}${anchor})`

    const absolute = join(ROOT, resolved)
    if (!existsSync(absolute)) {
      broken.push(`${sourcePath} → ${rawPath}`)
      return match
    }
    if (resolved.startsWith("site/src/content/docs/") && resolved.endsWith(".md")) {
      const slug = resolved.slice("site/src/content/docs/".length, -".md".length)
      const siteRoute = slug === "index" ? "/" : slug.endsWith("/index") ? `/${slug.slice(0, -"/index".length)}/` : `/${slug}/`
      return `[${label}](${siteRoute}${anchor})`
    }
    const kind = statSync(absolute).isDirectory() ? "tree" : "blob"
    return `[${label}](${GH}/${kind}/${BRANCH}/${resolved}${anchor})`
  })
  return rewritten.replace(ROUTED_BARE_LINK, (match, _label, href) => {
    const name = LINK_NAMES.get(href.split("#")[0])
    return name ? `[${name}](${href})` : match
  })
}

function rewriteLinks(sourcePath, markdown) {
  const lines = markdown.split("\n")
  const out = []
  let proseBuf = []
  let fenceChar = ""
  let fenceLen = 0

  const flushProse = () => {
    if (proseBuf.length) {
      out.push(rewriteNonFencedChunk(sourcePath, proseBuf.join("\n")))
      proseBuf = []
    }
  }

  for (const line of lines) {
    if (!fenceChar) {
      const m = line.match(FENCE_OPEN)
      if (m && (m[1][0] !== "`" || !m[2].includes("`"))) {
        flushProse()
        fenceChar = m[1][0]
        fenceLen = m[1].length
        // Expressive Code does not bundle a Dafny grammar. Make its plain-text fallback explicit
        // so production builds stay free of warnings on Dafny examples.
        out.push(/^ {0,3}```dafny\s*$/.test(line) ? line.replace("dafny", "text") : line)
        continue
      }
      proseBuf.push(line)
    } else {
      out.push(line)
      const closeRe = new RegExp(`^ {0,3}\\${fenceChar}{${fenceLen},}\\s*$`)
      if (closeRe.test(line)) {
        fenceChar = ""
        fenceLen = 0
      }
    }
  }
  flushProse()
  return out.join("\n")
}

const escapeTitle = (value) => value.replace(/\\/g, "\\\\").replace(/"/g, '\\"')

// Remove generated copies that are no longer published. Canonical repository
// documents and hand-maintained site pages are not touched.
const excludedPages = [
  "codebase-map.md",
  "diagnostics.md",
  "semantic-translation.md",
  "project/documentation-drift.md",
  "design/swift-checked.md",
  "design/generic-free-functions.md",
  "design/swift-generics.md",
  "design/swift-hashable.md",
  "design/swift-strings.md",
  "generation.md",
  "case-studies/talk-timer.md",
]
for (const page of [...DOCS.map((doc) => doc.out), ...excludedPages]) {
  rmSync(join(OUT, page), { force: true })
}
mkdirSync(OUT, { recursive: true })

for (const doc of DOCS) {
  const raw = readFileSync(join(ROOT, doc.src), "utf8")
  const { title, body } = titleAndBody(raw)
  const rewritten = rewriteLinks(doc.src, body)
  const target = join(OUT, doc.out)
  mkdirSync(dirname(target), { recursive: true })
  writeFileSync(target, `---\ntitle: "${escapeTitle(doc.title ?? title)}"\n---\n\n${rewritten}`)
}

if (broken.length) {
  const message =
    `[sync-docs] ${broken.length} broken repository link(s):\n  ${broken.join("\n  ")}`
  if (process.env.CI) throw new Error(message)
  console.warn(`${message}\n(warning only; this fails the build in CI)`)
}

console.log(`synced ${DOCS.length} docs → site/src/content/docs/`)
