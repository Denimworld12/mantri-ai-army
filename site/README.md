# The MANTRI AI Army website

A static site for GitHub Pages: plain HTML, CSS and a little JavaScript. There is
no build step, no framework, no cookies, no analytics and no third-party
requests. The fonts are served from `fonts/`.

| File | What it is |
|---|---|
| `index.html` | The whole page. |
| `styles.css` | All styling. Colours and sizes are in `:root` at the top. |
| `platforms.js` | **The platform status.** The download table, the hero badges, the download buttons and the FAQ answer are all drawn from it. |
| `site.js` | Draws the platform data into the page and runs the small interactions: the mobile menu, the decision card, the project tabs, the copy button, the steps rail and the scroll reveals. All motion stops when the visitor asks for reduced motion, and the page works with JavaScript off. |
| `logo-mark.svg`, `logo-wordmark.svg`, `logo-lockup.svg` | The logo: the mark (MANTRI, the chess minister), the name, and both together. Each has a `-dark` twin for dark backgrounds. Text is converted to outlines, so they need no font. |
| `favicon.svg`, `favicon-32.png`, `favicon-512.png`, `apple-touch-icon.png` | Icons, drawn from the logo mark. |
| `social-preview.svg`, `social-preview.png` | The 1200×630 picture shown when the link is shared. |
| `fonts/` | Bricolage Grotesque (headings) and Familjen Grotesk (text), variable, Latin, with their licence `Bricolage-Familjen-OFL.txt`. Inter and `Inter-OFL.txt` are kept for `social-preview.svg`. |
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

## Add real screenshots

The page has three empty slots for pictures of the app, each a `<template
data-screenshot-slot="...">` block in `index.html`:

| Slot | Where it sits | File to add |
|---|---|---|
| `hero-window` | Under the hero | `screenshots/hero-window.png` |
| `decision-card` | In "Your word, on a card" | `screenshots/decision-card.png` |
| `merge-card` | In "Your folder stays yours" (safety) | `screenshots/merge-card.png` |

To fill one: add the image under `site/screenshots/`, then replace the
`<template ...>` and `</template>` lines around its `<figure>` so the figure is
part of the page. Keep the `width`, `height` and `alt` attributes accurate.

**Before you publish any picture of the app window:** the project README says
the window's look and motion closely follow another product, so it must have a
lawyer's review before any public release, demo or marketing picture. The site
ships with no screenshots for that reason; it uses simple drawings instead.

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

The logo mark is drawn on a 64-unit grid in `logo-mark.svg`; `favicon.svg`, the
lockups and `social-preview.svg` repeat the same shapes, so change them
together. The wordmark is Inter Black ("MANTRI") and Inter Semibold ("AI Army")
converted to outlines, so the logo files keep Inter even though the page text
uses other fonts.

After editing, re-render the PNGs at the same sizes: `social-preview.png`
1200×630, `favicon-32.png` 32×32, `favicon-512.png` 512×512 and
`apple-touch-icon.png` 180×180, in any browser or SVG tool, for example by
opening the SVG in Chrome with a 1200×630 window and taking a screenshot.

## Rules for the words

Every product claim on the page comes from the project README. Do not add
numbers, quotes, star counts or pictures that are not real. The page has a
strict Content Security Policy: no inline scripts or `style=` attributes.
