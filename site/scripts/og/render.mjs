// Renders the social cards in cards.html to site/public/og*.jpg.
//
//   npm --prefix site ci          # provides the site's fonts
//   node site/scripts/og/render.mjs
//
// Needs Playwright with Chromium. Playwright is not a repo dependency: use any
// install require() can find (a global one works with NODE_PATH="$(npm root -g)").
import { dirname, join } from 'node:path';
import { fileURLToPath, pathToFileURL } from 'node:url';
import { createRequire } from 'node:module';

const { chromium } = createRequire(import.meta.url)('playwright');

const here = dirname(fileURLToPath(import.meta.url));
const out = join(here, '..', '..', 'public');
const cards = { og: 'og.jpg', 'og-server': 'og-server.jpg' };

const browser = await chromium.launch();
try {
  const page = await browser.newPage({ viewport: { width: 1200, height: 1300 }, deviceScaleFactor: 1 });
  await page.goto(pathToFileURL(join(here, 'cards.html')).href);
  await page.evaluate(() => document.fonts.ready);
  for (const [id, name] of Object.entries(cards)) {
    await page.locator(`#${id}`).screenshot({ path: join(out, name), type: 'jpeg', quality: 86 });
    console.log(`site/public/${name}`);
  }
} finally {
  await browser.close();
}
