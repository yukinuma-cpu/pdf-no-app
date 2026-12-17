// Print a local HTML file to an A4 PDF using pinned Playwright Chromium.
// Usage: node chromium_pdf.mjs <input.html> <output.pdf>

import { pathToFileURL } from 'node:url';
import path from 'node:path';
import { chromium } from 'playwright';

const [, , inputHtml, outputPdf] = process.argv;
if (!inputHtml || !outputPdf) {
  console.error('Usage: node chromium_pdf.mjs <input.html> <output.pdf>');
  process.exit(2);
}

const executablePath = process.env.PLAYWRIGHT_CHROMIUM_EXECUTABLE_PATH || undefined;
const browser = await chromium.launch({
  headless: true,
  executablePath,
  args: ['--no-sandbox', '--font-render-hinting=none'],
});

try {
  const page = await browser.newPage();
  const fileUrl = pathToFileURL(path.resolve(inputHtml)).href;
  await page.goto(fileUrl, { waitUntil: 'networkidle' });
  await page.evaluate(() => document.fonts.ready);
  await page.pdf({
    path: path.resolve(outputPdf),
    format: 'A4',
    printBackground: true,
    preferCSSPageSize: true,
  });
} finally {
  await browser.close();
}
