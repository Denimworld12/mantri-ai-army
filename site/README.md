# The MANTRI AI Army website

A static site for GitHub Pages: plain HTML, CSS and a little JavaScript. There is
no build step, no framework, no cookies, no analytics and no third-party
requests. The fonts are served from `fonts/`.

| File | What it is |
|---|---|
| `index.html` | The whole page. |
| `styles.css` | All styling. Colours and sizes are in `:root` at the top; the colours are the app's own, from `Sources/MantriAppUI/Web/window.css`, so the page and the app look like one product. |
| `platforms.js` | **The platform status.** The download table, the hero badges, the download buttons and the FAQ answer are all drawn from it. |
| `site.js` | Draws the platform data into the page and runs the small interactions: the mobile menu, the project tabs, the copy button, the steps rail and the scroll reveals. All motion stops when the visitor asks for reduced motion, and the page works with JavaScript off. |
| `logo-mark.svg`, `logo-wordmark.svg`, `logo-lockup.svg` | The logo: the mark (MANTRI, the minister), the name, and both together. Each has a `-dark` twin for dark backgrounds. Text is converted to outlines, so they need no font. |
| `favicon.svg`, `favicon-32.png`, `favicon-512.png`, `apple-touch-icon.png` | Icons, drawn from the logo mark. |
| `social-preview.svg`, `social-preview.png` | The 1200×630 picture shown when the link is shared. |
| `screenshots/` | Pictures of the app's own window, showing a sample project with simulated data. See [Screenshots](#screenshots). |
| `fonts/` | The app's own fonts, copied from `Sources/MantriAppUI/Web/fonts/`: Space Grotesk (headings and text) and JetBrains Mono (code), with their licences `OFL-SpaceGrotesk.txt` and `OFL-JetBrainsMono.txt`. Inter and `Inter-OFL.txt` are kept for `social-preview.svg`. |
| `.nojekyll` | Tells GitHub Pages to serve the files as they are. |

## Preview it locally

```sh
python3 -m http.server 8000 --directory site
```

Then open <http://localhost:8000/>. Use a local server rather than opening
`index.html` from disk: browsers block the font preload over `file://`.

## Change a platform's status

Open `platforms.js` and change one `status:` value, for example Windows from
`"in-progress"` to `"available"`, and give it a `download:` link. The table,
badges, download button and FAQ all follow. The wording for every status is
already written next to each system, under `says`; check it still matches
the README before publishing.

Visitors with JavaScript turned off see two fixed copies instead: the hero
badges and the first FAQ answer in `index.html`, each marked with a "No-JS
fallback" comment. Update them in the same change.

Only mark a system `available` once a build for it is published on the
Releases page.

## Update the install guide for a new release

The **Install** section of `index.html` (`id="install"`) copies the "Install
and first open", "Updating", "Known limits", licence and reporting parts of the
release notes, including the `.dmg` file name, its SHA-256 and the commit it was
built from. When a new release is published, update them from its release page
in the same change as the `download` link in `platforms.js`.

## Screenshots

The pictures in `screenshots/` are the app's real window (`Sources/MantriAppUI/Web`)
rendered with the sample projects of its test harness, so every caption says
the data is simulated. Keep it that way: never show a picture of something the
app does not do.

Each render is 1180×760 points at 1.5×, framed as the macOS window it runs in:
rounded corners, a faint edge and the three window buttons drawn in the empty
strip the app leaves for them (it hides the title bar). The frame is drawn, not
captured from a Mac; only the page inside it is the app's own.

| File | Where it sits | What it shows |
|---|---|---|
| `decision-card.webp` | Hero, right column | The whole window: a Decision card from ACHARYA, with SENAPATI at work beside it. 1770 px wide. |
| `decision-card-narrow.webp` | Hero, phones | The same card cropped to the question. 1000 px wide. |
| `how-order.webp` | How it works, step 1 | The whole window: the court around MANTRI and an order on its way to ACHARYA. 1770 px wide. |
| `how-plan.webp` | How it works, step 2 | The whole window: an open order, with ACHARYA's plan and SENAPATI's proceedings. 1770 px wide. |
| `how-merge.webp` | How it works, step 3 | The whole window: a Merge card waiting for Seal and merge. 1770 px wide. |

The page also has empty slots, each a `<template data-screenshot-slot="...">`
block in `index.html`:

| Slot | Where it sits | File to add |
|---|---|---|
| `decision-card` | In "Your word, on a card" | `screenshots/decision-card.png` |
| `merge-card` | In "Your folder stays yours" (safety) | `screenshots/merge-card.png` |

To fill one: add the image under `site/screenshots/`, then replace the
`<template ...>` and `</template>` lines around its `<figure>` so the figure is
part of the page. Keep the `width`, `height` and `alt` attributes accurate.

## Publish on GitHub Pages

1. In the repository, go to **Settings › Pages › Build and deployment** and set
   **Source** to **GitHub Actions**. This is a one-time setting.
2. Merge to `main`. `.github/workflows/pages.yml` deploys `site/` on every push
   to `main` that touches `site/` or the workflow file, on a Linux runner with no secrets. It can
   also be run by hand from the Actions tab.

The site will be at <https://denimworld12.github.io/mantri-ai-army/>. If it
moves (another owner, or a custom domain), update the `canonical`, `og:url`,
`og:image` and `twitter:image` addresses at the top of `index.html`; link
previews need absolute addresses.

## Change the social picture, logo or icons

The logo is a royal crest: a crown (the king) over a heraldic shield that holds
the minister's seal (MANTRI, the chief minister), between two laurel sprigs. The
mark is drawn on a 64-unit grid in `logo-mark.svg`; `favicon.svg` is a bolder,
filled form of the same crest for tiny sizes, and the lockups and
`social-preview.svg` repeat the detailed shapes, so change them together. The
plain files are midnight (`#05060b`) for light backgrounds and the `-dark` twins
are cyan (`#7cd9ff`) for dark ones. The wordmark is Cinzel ("MANTRI" and
"AI ARMY") converted to outlines (licence in `fonts/OFL-Cinzel.txt`), so the logo
files need no font. `Scripts/AppIcon.svg` is the macOS app icon source: the same
crest on a midnight rounded square.

After editing, re-render the PNGs at the same sizes: `social-preview.png`
1200×630, `favicon-32.png` 32×32, `favicon-512.png` 512×512 and
`apple-touch-icon.png` 180×180 (and, for the app, `Scripts/AppIcon.png` and
`Scripts/AppIcon.icns`), in any browser or SVG tool, for example by
opening the SVG in Chrome with a 1200×630 window and taking a screenshot.

## Rules for the words

Every product claim on the page comes from the project README. Do not add
numbers, quotes, star counts or pictures that are not real. The page has a
strict Content Security Policy: no inline scripts or `style=` attributes.
