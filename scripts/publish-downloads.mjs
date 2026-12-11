// Publishes a release's files to downloads.thoughtsonthingsllc.com.
//
// The release jobs attach every artifact to the GitHub release. This script
// runs once they are all done: it downloads those assets, uploads them to the
// `downloads` R2 bucket under vantage/, and writes the desktop updater feed.
//
//   vantage/<versioned file>      every file, kept forever, cached immutably
//   vantage/<versioned file>.sha256
//   vantage/latest/<stable name>  copies of the newest release, version-free
//                                 names for links that should never change
//   vantage/latest.json           the tauri updater feed, uploaded last
//
// Last, it adds a Download section to the GitHub release notes that links each
// installer on the downloads site, so readers do not have to pick through the
// release's raw asset list (updater payloads, signatures, checksums).
//
// It is also the single authoritative writer of latest.json: the desktop
// matrix finishes in parallel, so the feed is rebuilt here from the assets
// that actually made it onto the release.

import { createHash } from 'node:crypto';
import { spawnSync } from 'node:child_process';
import { mkdirSync, mkdtempSync, readFileSync, readdirSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';

export const BUCKET = 'downloads';
export const PREFIX = 'vantage';
export const BASE_URL = `https://downloads.thoughtsonthingsllc.com/${PREFIX}`;
const WRANGLER = 'wrangler@4.165.0';

const IMMUTABLE = 'public, max-age=31536000, immutable';
const SHORT_LIVED = 'public, max-age=300';

/** The platforms a signed desktop release must serve, each with the asset
 *  name patterns that carry its update payload, in preference order (the
 *  NSIS installer outranks the MSI on Windows: it supports the passive
 *  install mode the updater configures). */
export const PLATFORMS = [
  { key: 'windows-x86_64', patterns: [/x64[-_]setup\.exe$/i, /x64[^/]*\.msi$/i] },
  { key: 'darwin-aarch64', patterns: [/aarch64\.app\.tar\.gz$/i] },
  { key: 'darwin-x86_64', patterns: [/(x64|x86_64)\.app\.tar\.gz$/i] },
  { key: 'linux-x86_64', patterns: [/(amd64|x86_64|x64)[^/]*\.AppImage$/i] },
];

/** Release assets that are rebuilt here rather than copied. */
const REGENERATED = new Set(['latest.json', 'SHA256SUMS']);
const CLI_ARCHIVE = /^vantage-([a-z0-9_]+-[a-z0-9_]+)\.(tar\.gz|zip)$/;

const escapeRegExp = (text) => text.replace(/[.*+?^${}()|[\]\\]/g, '\\$&');

/**
 * Maps release asset names to bucket file names. `name` is the versioned name
 * every release keeps; `latest` is the version-free alias, or null for files
 * that only make sense next to their versioned parent (updater signatures).
 * The CLI archives are the one family released without a version in the name,
 * so they gain one here and keep their current name as the alias.
 */
export function planFiles(assetNames, version) {
  const embedded = new RegExp(`[-_]${escapeRegExp(version)}(?:-1)?(?=[._-])`);
  const files = [];
  for (const source of assetNames) {
    if (REGENERATED.has(source)) continue;
    const cli = CLI_ARCHIVE.exec(source);
    if (cli) {
      files.push({ source, name: `vantage-${version}-${cli[1]}.${cli[2]}`, latest: source });
      continue;
    }
    if (!embedded.test(source)) {
      throw new Error(`${source} has no ${version} in its name, so it would overwrite other releases`);
    }
    files.push({ source, name: source, latest: source.endsWith('.sig') ? null : source.replace(embedded, '') });
  }
  return files;
}

/**
 * Builds the tauri updater feed. A platform is included only when both its
 * artifact and the artifact's `.sig` are present; everything else lands in
 * `missing` so the caller can decide how loud to be.
 */
export function buildFeed(assets, { version, pubDate, readSignature }) {
  const platforms = {};
  const missing = [];
  for (const { key, patterns } of PLATFORMS) {
    let entry = null;
    for (const pattern of patterns) {
      const artifact = assets.find((asset) => pattern.test(asset.name));
      const signature = artifact && assets.find((asset) => asset.name === `${artifact.name}.sig`);
      if (artifact && signature) {
        entry = { signature: readSignature(signature.name), url: artifact.url };
        break;
      }
    }
    if (entry) platforms[key] = entry;
    else missing.push(key);
  }
  return { feed: { version, pub_date: pubDate, platforms }, missing };
}

/** The rows of a release's Download section: each link names the release
 *  asset pattern it points at, and rows or links whose file is missing from
 *  the release are left out. */
const DOWNLOAD_TABLES = [
  {
    title: 'Desktop app',
    rows: [
      ['Windows (x64)', [['Installer (.exe)', /_x64-setup\.exe$/], ['.msi', /_x64[^/]*\.msi$/]]],
      ['macOS (Apple silicon)', [['.dmg', /_aarch64\.dmg$/]]],
      ['macOS (Intel)', [['.dmg', /_x64\.dmg$/]]],
      ['Linux (x64)', [['.AppImage', /_amd64\.AppImage$/], ['.deb', /_amd64\.deb$/], ['.rpm', /\.x86_64\.rpm$/]]],
    ],
  },
  {
    title: 'Command-line tool',
    rows: [
      ['Windows (x64)', [['.zip', /-x86_64-windows\.zip$/]]],
      ['macOS (Apple silicon)', [['.tar.gz', /-aarch64-macos\.tar\.gz$/]]],
      ['macOS (Intel)', [['.tar.gz', /-x86_64-macos\.tar\.gz$/]]],
      ['Linux (x64)', [['.tar.gz', /-x86_64-linux\.tar\.gz$/]]],
      ['Linux (arm64)', [['.tar.gz', /-aarch64-linux\.tar\.gz$/]]],
    ],
  },
];

export const DOWNLOADS_START = '<!-- vantage-downloads:start -->';
export const DOWNLOADS_END = '<!-- vantage-downloads:end -->';

/**
 * Renders the Download section for a release from its planned bucket files
 * (`planFiles` output). Links point at the versioned files, which never move.
 */
export function downloadsSection(files, version) {
  const names = files.map((file) => file.name).filter((name) => !name.endsWith('.sig'));
  const url = (name) => `${BASE_URL}/${encodeURIComponent(name)}`;
  const lines = [DOWNLOADS_START, '## Download', ''];
  for (const { title, rows } of DOWNLOAD_TABLES) {
    const rendered = [];
    for (const [platform, links] of rows) {
      const found = links.flatMap(([label, pattern]) => {
        const name = names.find((candidate) => pattern.test(candidate));
        return name ? [`[${label}](${url(name)})`] : [];
      });
      if (found.length > 0) rendered.push(`| ${platform} | ${found.join(' · ')} |`);
    }
    if (rendered.length === 0) continue;
    lines.push(`**${title}**`, '', '| Platform | Download |', '| --- | --- |', ...rendered, '');
  }
  if (names.some((name) => name.endsWith('.tgz'))) {
    lines.push(`**Web viewer:** \`npm install @thoughts-on-things/vantage-mc@${version}\``, '');
  }
  lines.push(`Every file has a \`.sha256\` checksum next to it on [the downloads site](${BASE_URL}/).`, DOWNLOADS_END);
  return lines.join('\n');
}

/** Puts `section` into a release body, replacing an earlier copy of it so a
 *  republish does not stack a second one. */
export function withDownloads(body, section) {
  const text = (body ?? '').replace(/\r\n/g, '\n');
  const start = text.indexOf(DOWNLOADS_START);
  const end = text.indexOf(DOWNLOADS_END);
  if (start !== -1 && end > start) {
    return text.slice(0, start) + section + text.slice(end + DOWNLOADS_END.length);
  }
  const trimmed = text.trimEnd();
  return trimmed ? `${trimmed}\n\n${section}\n` : `${section}\n`;
}

/** Orders versions by SemVer precedence (build metadata is not expected). */
export function compareVersions(a, b) {
  const parse = (v) => {
    const text = String(v).replace(/^v/, '');
    const dash = text.indexOf('-');
    const core = dash === -1 ? text : text.slice(0, dash);
    return { nums: core.split('.').map((n) => Number.parseInt(n, 10) || 0), pre: dash === -1 ? [] : text.slice(dash + 1).split('.') };
  };
  const x = parse(a);
  const y = parse(b);
  for (let i = 0; i < 3; i += 1) {
    const diff = (x.nums[i] ?? 0) - (y.nums[i] ?? 0);
    if (diff !== 0) return Math.sign(diff);
  }
  // A release outranks any of its pre-releases.
  if (x.pre.length === 0 || y.pre.length === 0) return Math.sign(y.pre.length - x.pre.length);
  for (let i = 0; i < Math.max(x.pre.length, y.pre.length); i += 1) {
    const p = x.pre[i];
    const q = y.pre[i];
    if (p === undefined) return -1;
    if (q === undefined) return 1;
    const pNum = /^\d+$/.test(p);
    const qNum = /^\d+$/.test(q);
    if (pNum && qNum) {
      const diff = Number(p) - Number(q);
      if (diff !== 0) return Math.sign(diff);
    } else if (pNum !== qNum) {
      return pNum ? -1 : 1;
    } else if (p !== q) {
      return p < q ? -1 : 1;
    }
  }
  return 0;
}

/** The version the live feed serves, or null when there is no feed yet. */
async function publishedVersion() {
  const response = await fetch(`${BASE_URL}/latest.json`, { cache: 'no-store' });
  if (response.status === 404) return null;
  if (!response.ok) throw new Error(`Could not read ${BASE_URL}/latest.json: HTTP ${response.status}`);
  return (await response.json()).version ?? null;
}

export function contentType(name) {
  if (name.endsWith('.json')) return 'application/json';
  if (name.endsWith('.sha256') || name.endsWith('.sig')) return 'text/plain; charset=utf-8';
  return 'application/octet-stream';
}

function run(command, args) {
  const result = spawnSync(command, args, { encoding: 'utf8', windowsHide: true, stdio: ['ignore', 'pipe', 'pipe'] });
  if (result.error) {
    throw new Error(`${command} ${args.join(' ')} could not start: ${result.error.message}`);
  }
  if (result.status !== 0) {
    const output = result.stderr || result.stdout || `exit code ${result.status}`;
    throw new Error(`${command} ${args.join(' ')} failed:\n${output}`);
  }
  return result.stdout;
}

function sha256(path) {
  return createHash('sha256').update(readFileSync(path)).digest('hex');
}

async function main() {
  const tag = process.env.TAG_NAME;
  const repository = process.env.GITHUB_REPOSITORY;
  const version = process.env.VERSION || tag?.replace(/^v/, '');
  const dryRun = process.env.DRY_RUN === '1';
  if (!tag || !version || !repository) {
    throw new Error('TAG_NAME and GITHUB_REPOSITORY are required');
  }

  const workdir = mkdtempSync(join(tmpdir(), 'vantage-downloads-'));
  try {
    const assetsDir = join(workdir, 'assets');
    run('gh', ['release', 'download', tag, '--repo', repository, '--dir', assetsDir]);
    const files = planFiles(readdirSync(assetsDir).sort(), version);
    if (files.length === 0) throw new Error(`Release ${tag} has no assets to publish`);

    const uploads = [];
    const put = (file, key, cacheControl) => uploads.push({ file, key: `${PREFIX}/${key}`, cacheControl });
    const aliases = [];
    const outDir = join(workdir, 'out');
    mkdirSync(outDir);

    for (const { source, name, latest } of files) {
      const path = join(assetsDir, source);
      put(path, name, IMMUTABLE);
      if (name.endsWith('.sig')) continue;
      const digest = sha256(path);
      const checksum = join(outDir, `${name}.sha256`);
      writeFileSync(checksum, `${digest}  ${name}\n`);
      put(checksum, `${name}.sha256`, IMMUTABLE);
      if (latest) {
        const aliasChecksum = join(outDir, `latest-${latest}.sha256`);
        writeFileSync(aliasChecksum, `${digest}  ${latest}\n`);
        aliases.push([path, `latest/${latest}`], [aliasChecksum, `latest/${latest}.sha256`]);
      }
    }
    // Republishing an older tag restores its versioned files but must not roll
    // latest/ and the update feed back past what is already live.
    const live = await publishedVersion();
    const promote = live === null || compareVersions(version, live) >= 0;
    if (!promote) {
      console.log(`${live} is already live; publishing ${version}'s versioned files only.`);
    }

    // Aliases only move once every versioned file they point at is in place.
    if (promote) for (const [file, key] of aliases) put(file, key, SHORT_LIVED);

    let feedPath = null;
    if (!promote) {
      // Leave latest/ and the feed alone.
    } else if (files.some((file) => file.name.endsWith('.sig'))) {
      const { feed, missing } = buildFeed(
        files.map(({ name }) => ({ name, url: `${BASE_URL}/${encodeURIComponent(name)}` })),
        {
          version,
          pubDate: new Date().toISOString(),
          readSignature: (name) => {
            const source = files.find((file) => file.name === name).source;
            return readFileSync(join(assetsDir, source), 'utf8').trim();
          },
        },
      );
      // Updater artifacts exist, so every platform must have made it: a feed
      // that silently omits one would strand that platform's installs.
      if (missing.length > 0) {
        throw new Error(`Release ${tag} is missing updater artifacts for: ${missing.join(', ')}`);
      }
      feedPath = join(outDir, 'latest.json');
      writeFileSync(feedPath, `${JSON.stringify(feed, null, 2)}\n`);
      if (dryRun) console.log(readFileSync(feedPath, 'utf8'));
      // Last, so the feed never names a file that is not downloadable yet.
      put(feedPath, 'latest.json', SHORT_LIVED);
    } else {
      console.log('No updater signatures on this release (signing key not configured); leaving the feed alone.');
    }

    for (const { file, key, cacheControl } of uploads) {
      const args = ['--yes', WRANGLER, 'r2', 'object', 'put', `${BUCKET}/${key}`, '--file', file, '--remote',
        '--content-type', contentType(key), '--cache-control', cacheControl];
      if (dryRun) {
        console.log(`would upload ${key} (${cacheControl})`);
        continue;
      }
      for (let attempt = 1; ; attempt += 1) {
        try {
          run('npx', args);
          console.log(`uploaded ${key}`);
          break;
        } catch (error) {
          if (attempt === 3) throw error;
          console.log(`retrying ${key}: ${error.message.split('\n')[0]}`);
          await new Promise((done) => setTimeout(done, attempt * 5000));
        }
      }
    }

    // Desktop installs from before the move poll the GitHub release's
    // latest.json. Keep publishing it there (pointing at the downloads site) so
    // they update onto a build that polls the new feed.
    if (feedPath && !dryRun) {
      run('gh', ['release', 'upload', tag, '--repo', repository, feedPath, '--clobber']);
    }
    // Only once every linked file is live.
    const section = downloadsSection(files, version);
    if (dryRun) {
      console.log(section);
    } else {
      const release = JSON.parse(run('gh', ['api', `repos/${repository}/releases/tags/${tag}`]));
      const body = withDownloads(release.body, section);
      if (body !== release.body) {
        run('gh', ['api', '-X', 'PATCH', `repos/${repository}/releases/${release.id}`, '-f', `body=${body}`]);
        console.log(`Added the Download section to the ${tag} release notes`);
      }
    }
    console.log(`${dryRun ? 'Planned' : 'Published'} ${uploads.length} objects for ${tag} to ${BASE_URL}/`);
  } finally {
    rmSync(workdir, { recursive: true, force: true });
  }
}

if (process.argv[1] && resolve(process.argv[1]) === fileURLToPath(import.meta.url)) {
  main().catch((error) => {
    console.error(error.message);
    process.exit(1);
  });
}
