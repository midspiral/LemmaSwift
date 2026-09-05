import { defineConfig } from "astro/config"
import starlight from "@astrojs/starlight"
import starlightLinksValidator from "starlight-links-validator"

export default defineConfig({
  site: "https://docs.lemmaswift.org",
  server: {
    allowedHosts: ["localhost4321.metareflective.space"],
  },
  integrations: [
    starlight({
      components: {
        SiteTitle: "./src/components/SiteTitle.astro",
        ThemeSelect: "./src/components/ThemeSelect.astro",
        SocialIcons: "./src/components/SocialIcons.astro",
      },
      customCss: [
        "@fontsource/dm-sans/400.css",
        "@fontsource/dm-sans/500.css",
        "@fontsource/dm-sans/600.css",
        "@fontsource/dm-sans/700.css",
        "@fontsource/jetbrains-mono/400.css",
        "@fontsource/jetbrains-mono/600.css",
        "./src/styles/custom.css",
      ],
      plugins: [starlightLinksValidator()],
      favicon: "/favicon.svg",
      title: "LemmaSwift",
      description: "A verification toolchain for Swift — prove contracts by translating an exact subset to Dafny.",
      social: [
        {
          icon: "github",
          label: "GitHub",
          href: "https://github.com/midspiral/LemmaSwift",
        },
      ],
      sidebar: [
        {
          label: "Start here",
          items: [
            { label: "What is LemmaSwift?", link: "/" },
            { label: "Installation", link: "/installation/" },
            { label: "How the loop works", link: "/how-the-loop-works/" },
            { label: "Hello, LemmaSwift", link: "/tutorials/hello-lemmaswift/" },
            { label: "Project overview", link: "/project-overview/" },
          ],
        },
        {
          label: "Reference",
          items: [
            { label: "CLI (lemmaswift)", link: "/reference/cli/" },
            { label: "Verified Swift subset", link: "/subset/" },
            { label: "Annotations & contracts", link: "/annotations/" },
            { label: "Semantic translation", link: "/semantic-translation/" },
            { label: "Diagnostics", link: "/diagnostics/" },
          ],
        },
        {
          label: "Design",
          items: [
            { label: "Design rationale", link: "/design/" },
            { label: "Swift-checked integers", link: "/design/swift-checked/" },
            { label: "String verification", link: "/design/swift-strings/" },
            { label: "Generic free functions", link: "/design/generic-free-functions/" },
            { label: "Generic roadmap", link: "/design/swift-generics/" },
            { label: "Hashable & collections", link: "/design/swift-hashable/" },
          ],
        },
        {
          label: "Under the hood",
          items: [
            { label: "Toolchain architecture", link: "/codebase-map/" },
            { label: "Generation roadmap", link: "/generation/" },
            { label: "Talk Timer findings", link: "/case-studies/talk-timer/" },
            { label: "Documentation drift audit", link: "/project/documentation-drift/" },
          ],
        },
      ],
    }),
  ],
})
