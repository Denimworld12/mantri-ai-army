/*
 * ============================================================================
 *  PLATFORM STATUS: the one place to say which systems MANTRI runs on.
 * ============================================================================
 *
 *  The platform table, the hero badges, the download buttons and the FAQ
 *  answer about systems are all drawn from this block.
 *
 *  To mark a system as shipped, change its `status` line, for example:
 *
 *      status: "in-progress",   ->   status: "available",
 *
 *  Each system already has the words for every status under `says`, and an
 *  available system links to its `download` address (the Releases page unless
 *  you give a closer one). Allowed statuses:
 *
 *      "available"     a build people can download today
 *      "in-progress"   being built, nothing to download yet
 *      "not-released"  no release; at most something to build from source
 *
 *  Only mark a system "available" once its build is on the Releases page.
 * ============================================================================
 */
window.MANTRI_PLATFORMS = {
  repoUrl: "https://github.com/Denimworld12/mantri-ai-army",
  releasesUrl: "https://github.com/Denimworld12/mantri-ai-army/releases",

  platforms: [
    {
      id: "macos",
      name: "macOS",
      status: "available",
      download: "https://github.com/Denimworld12/mantri-ai-army/releases/tag/v0.1.0",
      downloadLabel: "Download for Mac",
      says: {
        "available": {
          short: "Preview 0.1.0",
          detail: "The app, with its window. Needs a Mac with Apple silicon (M1 or later) and macOS 15 or later; Intel Macs are not supported. The build is signed ad hoc and not notarized, so macOS asks you to allow it the first time you open it.",
        },
        "in-progress": { short: "In progress", detail: "A new Mac build is being prepared." },
        "not-released": { short: "Not released", detail: "No Mac build is released." },
      },
      moreUrl: "https://github.com/Denimworld12/mantri-ai-army/releases/tag/v0.1.0",
      moreLabel: "Release notes and install steps",
    },
    {
      id: "windows",
      name: "Windows",
      status: "in-progress",
      download: "",
      downloadLabel: "Download for Windows",
      says: {
        "available": {
          short: "Available",
          detail: "A Windows build is on the Releases page.",
        },
        "in-progress": {
          short: "In progress",
          detail: "No installer yet. Two routes are being built: MANTRI's engine inside WSL2, with a guided installer and a Windows window, and a native Windows engine. Neither has run on a real Windows PC yet.",
        },
        "not-released": { short: "Not released", detail: "No Windows build is released." },
      },
      moreUrl: "https://github.com/Denimworld12/mantri-ai-army/issues/190",
      moreLabel: "Follow issue #190",
    },
    {
      id: "linux",
      name: "Linux",
      status: "not-released",
      download: "",
      downloadLabel: "Download for Linux",
      says: {
        "available": {
          short: "Available",
          detail: "A Linux build is on the Releases page.",
        },
        "in-progress": {
          short: "In progress",
          detail: "A Linux release is being prepared. No build to download yet.",
        },
        "not-released": {
          short: "Engine only",
          detail: "No release and no window. The engine and its mantri-court terminal command build from source on Linux (Ubuntu 22.04 or later), and the engine's tests pass there, but no real order has been run on Linux yet.",
        },
      },
      moreUrl: "https://github.com/Denimworld12/mantri-ai-army",
      moreLabel: "Source on GitHub",
    },
  ],
};
