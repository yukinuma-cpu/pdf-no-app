#!/usr/bin/env node
// Google Play Developer API client for CI: internal-track releases and store
// listings. No dependencies; Node 20+ (global fetch).
//
// Authentication: an OAuth access token in PLAY_ACCESS_TOKEN with the
// androidpublisher scope, minted by Workload Identity Federation in CI
// (google-github-actions/auth). No key files.
//
// Safety: this tool releases to the internal track only, and commits listing
// changes with changesNotSentForReview=true. It never touches production or
// open or closed testing. In an app whose changes are sent for review
// automatically, a listing is saved (and so submitted) only with
// --send-for-review. See
// docs/PLAY_PUBLISHING.md.
//
// Usage:
//   publish.mjs internal --config <json> --aab <file> [--notes <dir>] [--validate-only]
//   publish.mjs listing  --config <json> [--text <dir>] [--images <dir>] [--commit] [--send-for-review]
//   publish.mjs pull     --config <json> --out <dir>
//
// --config is a JSON file: { "packageName": "...", "screenshotOrder": [...] }.

import { readFileSync, readdirSync, existsSync, mkdirSync, writeFileSync, statSync } from 'node:fs';
import { join, basename, extname } from 'node:path';

const API = 'https://androidpublisher.googleapis.com/androidpublisher/v3/applications';
const UPLOAD = 'https://androidpublisher.googleapis.com/upload/androidpublisher/v3/applications';

// The only track this tool writes to. Widening it is a deliberate code change.
const ALLOWED_TRACK = 'internal';
const AUTO_REVIEW = /changesNotSentForReview must not be set/;
const IMAGE_TYPES = ['phoneScreenshots', 'sevenInchScreenshots', 'tenInchScreenshots', 'featureGraphic', 'icon'];
const TEXT_FIELDS = { title: 'title.txt', shortDescription: 'short_description.txt', fullDescription: 'full_description.txt' };
const LIMITS = { title: 30, shortDescription: 80, fullDescription: 4000, releaseNotes: 500 };

function parseArgs(argv) {
  const [command, ...rest] = argv;
  const opts = {};
  for (let i = 0; i < rest.length; i++) {
    const a = rest[i];
    if (!a.startsWith('--')) throw new Error(`Unexpected argument: ${a}`);
    const key = a.slice(2);
    const next = rest[i + 1];
    if (next === undefined || next.startsWith('--')) opts[key] = true;
    else { opts[key] = next; i++; }
  }
  return { command, opts };
}

const token = process.env.PLAY_ACCESS_TOKEN;
function headers(extra = {}) {
  if (!token) throw new Error('PLAY_ACCESS_TOKEN is not set');
  return { Authorization: `Bearer ${token}`, ...extra };
}

async function call(method, url, { json, body, contentType } = {}) {
  const init = { method, headers: headers() };
  if (json !== undefined) {
    init.headers['Content-Type'] = 'application/json';
    init.body = JSON.stringify(json);
  } else if (body !== undefined) {
    init.headers['Content-Type'] = contentType;
    init.body = body;
  }
  const res = await fetch(url, init);
  const text = await res.text();
  let data = {};
  try { data = text ? JSON.parse(text) : {}; } catch { data = { raw: text.slice(0, 500) }; }
  if (!res.ok) {
    const msg = data.error?.message ?? data.raw ?? res.statusText;
    throw new Error(`${method} ${url.replace(/\?.*$/, '')} -> ${res.status}: ${msg}`);
  }
  return data;
}

class Edit {
  constructor(pkg) { this.pkg = pkg; this.id = null; }
  get base() { return `${API}/${this.pkg}/edits/${this.id}`; }
  async open() {
    this.id = (await call('POST', `${API}/${this.pkg}/edits`, { json: {} })).id;
    console.log(`edit opened`);
    return this;
  }
  async validate() { await call('POST', `${this.base}:validate`); console.log('edit validated'); }
  async commit({ notForReview }) {
    const q = notForReview ? '?changesNotSentForReview=true' : '';
    await call('POST', `${this.base}:commit${q}`);
    console.log(`edit committed${notForReview ? ' (changes not sent for review)' : ''}`);
  }
  async discard() {
    if (!this.id) return;
    try { await call('DELETE', this.base); console.log('edit discarded'); } catch (e) { console.warn(`discard failed: ${e.message}`); }
  }
}

function readConfig(path) {
  if (!path) throw new Error('--config is required');
  const cfg = JSON.parse(readFileSync(path, 'utf8'));
  if (!cfg.packageName) throw new Error('config.packageName is required');
  return cfg;
}

function readTrimmed(path) {
  return readFileSync(path, 'utf8').replace(/\r\n/g, '\n').trim();
}

// Release notes: <dir>/<language>.txt, e.g. ja-JP.txt, en-US.txt.
function readReleaseNotes(dir) {
  if (!dir) return [];
  const notes = [];
  for (const f of readdirSync(dir).filter((f) => f.endsWith('.txt')).sort()) {
    const text = readTrimmed(join(dir, f));
    if (!text) continue;
    if ([...text].length > LIMITS.releaseNotes) throw new Error(`${f}: release notes exceed ${LIMITS.releaseNotes} characters`);
    notes.push({ language: basename(f, '.txt'), text });
  }
  return notes;
}

async function releaseInternal(cfg, opts) {
  const aab = opts.aab;
  if (!aab || !existsSync(aab)) throw new Error('--aab must point to the signed App Bundle');
  const notes = readReleaseNotes(opts.notes);
  const status = opts.status ?? 'completed';
  if (!['completed', 'draft'].includes(status)) throw new Error('--status must be completed or draft');

  const edit = await new Edit(cfg.packageName).open();
  try {
    const size = statSync(aab).size;
    console.log(`uploading ${basename(aab)} (${(size / 1048576).toFixed(1)} MiB)`);
    const bundle = await call('POST', `${UPLOAD}/${cfg.packageName}/edits/${edit.id}/bundles?uploadType=media`, {
      body: readFileSync(aab), contentType: 'application/octet-stream',
    });
    const versionCode = String(bundle.versionCode);
    console.log(`bundle uploaded: versionCode ${versionCode}`);

    const release = { versionCodes: [versionCode], status };
    if (notes.length) release.releaseNotes = notes;
    if (opts.name) release.name = opts.name;
    await call('PUT', `${edit.base}/tracks/${ALLOWED_TRACK}`, { json: { track: ALLOWED_TRACK, releases: [release] } });
    console.log(`track ${ALLOWED_TRACK}: versionCode ${versionCode}, status ${status}, notes ${notes.map((n) => n.language).join(', ') || 'none'}`);

    if (opts['validate-only']) {
      await edit.validate();
      await edit.discard();
      return;
    }
    // Prefer not to send anything for review. Apps without managed publishing
    // reject that flag; this edit holds only the internal-track release, so
    // committing it there is the same as "Roll out to internal testing".
    try {
      await edit.commit({ notForReview: true });
    } catch (e) {
      if (!AUTO_REVIEW.test(e.message)) throw e;
      console.log('this app sends changes for review automatically; committing the internal release without the flag');
      await edit.commit({ notForReview: false });
    }
  } catch (e) {
    await edit.discard();
    throw e;
  }
}

function listDirs(dir) {
  return existsSync(dir) ? readdirSync(dir).filter((d) => statSync(join(dir, d)).isDirectory()).sort() : [];
}

function orderFiles(files, order) {
  if (!order?.length) return [...files].sort();
  const rank = (f) => {
    const i = order.findIndex((o) => basename(f, extname(f)) === o || basename(f).startsWith(o));
    return i < 0 ? order.length : i;
  };
  return [...files].sort((a, b) => rank(a) - rank(b) || a.localeCompare(b));
}

// Text:   <text>/<language>/{title,short_description,full_description}.txt
// Images: <images>/<language>/<imageType>/*.png|jpg
async function updateListing(cfg, opts) {
  const textDir = opts.text, imageDir = opts.images;
  if (!textDir && !imageDir) throw new Error('Give --text and/or --images');
  const edit = await new Edit(cfg.packageName).open();
  try {
    for (const lang of textDir ? listDirs(textDir) : []) {
      const listing = { language: lang };
      for (const [field, file] of Object.entries(TEXT_FIELDS)) {
        const p = join(textDir, lang, file);
        if (!existsSync(p)) continue;
        const v = readTrimmed(p);
        if ([...v].length > LIMITS[field]) throw new Error(`${lang}/${file}: exceeds ${LIMITS[field]} characters`);
        listing[field] = v;
      }
      await call('PATCH', `${edit.base}/listings/${lang}`, { json: listing });
      console.log(`listing ${lang}: ${Object.keys(listing).filter((k) => k !== 'language').join(', ')}`);
    }
    for (const lang of imageDir ? listDirs(imageDir) : []) {
      for (const type of listDirs(join(imageDir, lang))) {
        if (!IMAGE_TYPES.includes(type)) throw new Error(`Unknown image type ${type}; use ${IMAGE_TYPES.join(', ')}`);
        const dir = join(imageDir, lang, type);
        const files = orderFiles(readdirSync(dir).filter((f) => /\.(png|jpe?g)$/i.test(f)), cfg.screenshotOrder);
        if (!files.length) continue;
        await call('DELETE', `${edit.base}/listings/${lang}/${type}`);
        for (const f of files) {
          const ct = /\.png$/i.test(f) ? 'image/png' : 'image/jpeg';
          await call('POST', `${UPLOAD}/${cfg.packageName}/edits/${edit.id}/listings/${lang}/${type}?uploadType=media`, {
            body: readFileSync(join(dir, f)), contentType: ct,
          });
        }
        console.log(`images ${lang}/${type}: ${files.join(', ')}`);
      }
    }
    await edit.validate();
    if (!opts.commit) {
      console.log('validate only (pass --commit to save)');
      await edit.discard();
      return;
    }
    try {
      await edit.commit({ notForReview: true });
    } catch (e) {
      if (!AUTO_REVIEW.test(e.message)) throw e;
      // In an app that sends every change for review, saving the listing
      // submits it. Only do that when the operator asked for it.
      if (!opts['send-for-review']) {
        console.log('this app sends changes for review automatically; pass --send-for-review to save and submit the listing');
        throw e;
      }
      console.log('this app sends changes for review automatically; committing the listing for review');
      await edit.commit({ notForReview: false });
    }
  } catch (e) {
    await edit.discard();
    throw e;
  }
}

async function pullListing(cfg, opts) {
  if (!opts.out) throw new Error('--out is required');
  const edit = await new Edit(cfg.packageName).open();
  try {
    const { listings = [] } = await call('GET', `${edit.base}/listings`);
    for (const l of listings) {
      const dir = join(opts.out, l.language);
      mkdirSync(dir, { recursive: true });
      for (const [field, file] of Object.entries(TEXT_FIELDS)) {
        if (l[field] !== undefined) writeFileSync(join(dir, file), l[field].replace(/\s+$/, '') + '\n');
      }
      console.log(`pulled ${l.language}`);
    }
    const tracks = await call('GET', `${edit.base}/tracks`);
    for (const t of tracks.tracks ?? []) {
      for (const r of t.releases ?? []) console.log(`track ${t.track}: ${r.status} ${r.versionCodes?.join(',') ?? ''} ${r.name ?? ''}`);
    }
  } finally {
    await edit.discard();
  }
}

const { command, opts } = parseArgs(process.argv.slice(2));
const cfg = readConfig(opts.config);
const run = { internal: releaseInternal, listing: updateListing, pull: pullListing }[command];
if (!run) {
  console.error('Commands: internal, listing, pull');
  process.exit(2);
}
run(cfg, opts).catch((e) => {
  console.error(`error: ${e.message}`);
  process.exit(1);
});
