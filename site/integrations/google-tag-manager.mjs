/** @type {import("astro").AstroIntegration} */
const googleTagManager = {
  name: "google-tag-manager",
  hooks: {
    "astro:config:setup": ({ command, injectScript }) => {
      if (command !== "build") return

      const containerId = process.env.GOOGLE_TAG_MANAGER_ID?.trim()
      if (!containerId) return
      if (!/^GTM-[A-Z0-9]+$/.test(containerId)) {
        throw new Error("GOOGLE_TAG_MANAGER_ID must be a Google Tag Manager container ID (GTM- followed by letters and numbers)")
      }

      injectScript("head-inline", `
        (() => {
          const containerId = ${JSON.stringify(containerId)}
          window.dataLayer = window.dataLayer || []
          window.gtag = function () { window.dataLayer.push(arguments) }
          window.gtag("js", new Date())

          const tag = document.createElement("script")
          tag.async = true
          tag.src = "https://www.googletagmanager.com/gtm.js?id=" + containerId
          document.head.append(tag)
        })()
      `)
    },
  },
}

export default googleTagManager
