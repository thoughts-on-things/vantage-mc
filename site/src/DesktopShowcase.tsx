// The desktop app: a real screenshot of it, and the download panel.

import { useEffect, useState } from 'react';
import appShot from './assets/desktop-app.webp';
import { AppleIcon, DOWNLOADS, GITHUB, Icon, LinuxIcon, WindowsIcon } from './ui.js';

// Every release copies its installers to stable, version-free names under
// latest/, so these links always resolve to the newest build.
const ALL_DOWNLOADS = `${DOWNLOADS}/#vantage`;
const LATEST = `${DOWNLOADS}/vantage/latest`;
const UPDATER_FEED = `${DOWNLOADS}/vantage/latest.json`;
const CHANGELOG = `${GITHUB}/blob/main/CHANGELOG.md`;

const DOWNLOAD_LINKS = {
  windows: `${LATEST}/Vantage_x64-setup.exe`,
  macArm: `${LATEST}/Vantage_aarch64.dmg`,
  macIntel: `${LATEST}/Vantage_x64.dmg`,
  appImage: `${LATEST}/Vantage_amd64.AppImage`,
  deb: `${LATEST}/Vantage_amd64.deb`,
  rpm: `${LATEST}/Vantage.x86_64.rpm`,
};

/** The newest desktop version, read from the updater feed. Purely cosmetic:
 *  the links above work without it, so any failure just hides the label. */
function useLatestVersion(): string | null {
  const [version, setVersion] = useState<string | null>(null);
  useEffect(() => {
    let live = true;
    fetch(UPDATER_FEED)
      .then((r) => (r.ok ? r.json() : null))
      .then((feed: { version?: string } | null) => {
        if (live && feed?.version) setVersion(feed.version.replace(/^v/, ''));
      })
      .catch(() => {});
    return () => {
      live = false;
    };
  }, []);
  return version;
}

/** Browsers report Intel in the user agent even on Apple silicon, so the GPU
 *  renderer string is the only workable arch signal. Defaults to Apple
 *  silicon — the large majority of Macs in use — when the probe is blocked. */
function isAppleSiliconMac(): boolean {
  try {
    const gl = document.createElement('canvas').getContext('webgl');
    const info = gl?.getExtension('WEBGL_debug_renderer_info');
    const renderer = info ? String(gl?.getParameter(info.UNMASKED_RENDERER_WEBGL)) : '';
    if (/apple (m\d|gpu)/i.test(renderer)) return true;
    if (/intel|amd|radeon/i.test(renderer)) return false;
  } catch {
    /* fall through to the default */
  }
  return true;
}

export function DesktopShowcase() {
  const [os, setOs] = useState<'win' | 'mac' | 'linux' | 'other'>('other');
  const [macSilicon, setMacSilicon] = useState(true);

  useEffect(() => {
    const ua = navigator.userAgent;
    const p = (navigator.platform || '').toLowerCase();
    if (/win/i.test(ua) || p.includes('win')) setOs('win');
    else if (/mac/i.test(ua) || p.includes('mac')) {
      setOs('mac');
      // Probed once: the probe creates a GL context.
      setMacSilicon(isAppleSiliconMac());
    } else if (/linux|x11/i.test(ua) || p.includes('linux')) setOs('linux');
  }, []);

  const version = useLatestVersion();
  // The lead button follows the visitor's OS; Windows is the fallback for
  // platforms Vantage does not ship on.
  const lead =
    os === 'mac'
      ? {
          href: macSilicon ? DOWNLOAD_LINKS.macArm : DOWNLOAD_LINKS.macIntel,
          label: 'Download for macOS',
          Icon: AppleIcon,
          meta: macSilicon ? 'Apple silicon · .dmg · updates itself' : 'Intel · .dmg · updates itself',
        }
      : os === 'linux'
        ? {
            href: DOWNLOAD_LINKS.appImage,
            label: 'Download for Linux',
            Icon: LinuxIcon,
            meta: 'AppImage · x86-64 · updates itself',
          }
        : {
            href: DOWNLOAD_LINKS.windows,
            label: 'Download for Windows',
            Icon: WindowsIcon,
            meta: 'Signed installer · Windows 10 and 11 · updates itself',
          };

  return (
    <section className="desktop-section" id="desktop">
      <p className="kicker reveal">Desktop app</p>
      <h2 className="reveal">
        No command line <em>needed</em>
      </h2>
      <p className="lede reveal">
        Vantage Desktop finds your worlds from Minecraft, Prism, MultiMC, CurseForge, Modrinth, GDLauncher and
        Beacon. Pick one, and it renders the map and opens it. Updates install themselves.
      </p>

      <figure className="app-shot reveal">
        <div className="app-shot-frame">
          <div className="app-shot-bar" aria-hidden="true">
            <i />
            <i />
            <i />
            <span>Vantage</span>
          </div>
          <img
            src={appShot}
            alt="The Vantage desktop app with a world open: a textured 3D map of a coastline, the biome legend on the right and map controls along the bottom"
            width={1440}
            height={880}
            loading="lazy"
          />
        </div>
        <figcaption>The desktop app with the demo world open.</figcaption>
      </figure>

      {/* ---------- download panel ---------- */}
      <div className="download reveal">
        <div className="dl-lead">
          <a className="cta cta-primary dl-btn" href={lead.href} rel="noreferrer">
            <lead.Icon size={19} />
            {lead.label}
            <Icon.download size={17} className="dl-btn-arrow" />
          </a>
          <p className="dl-meta">
            {version ? `v${version} · ` : ''}
            {lead.meta}
          </p>
          <p className="dl-detected">
            <a href={ALL_DOWNLOADS} rel="noreferrer">
              All downloads
            </a>
            {' · '}
            <a href={CHANGELOG} rel="noreferrer">
              Release notes ↗
            </a>
          </p>
        </div>

        <ul className="dl-platforms" aria-label="Platform downloads">
          <li className="dl-plat dl-plat-live">
            <WindowsIcon size={22} />
            <span>
              <b>Windows</b>
              <small>Signed installer · x64</small>
            </span>
            <a className="dl-plat-btn" href={DOWNLOAD_LINKS.windows} rel="noreferrer" aria-label="Download for Windows">
              <Icon.download size={16} />
            </a>
          </li>
          <li className="dl-plat dl-plat-live">
            <AppleIcon size={22} />
            <span>
              <b>macOS</b>
              <small>Apple silicon &amp; Intel</small>
            </span>
            <span className="dl-plat-links">
              <a href={DOWNLOAD_LINKS.macArm} rel="noreferrer">M-series</a>
              <a href={DOWNLOAD_LINKS.macIntel} rel="noreferrer">Intel</a>
            </span>
          </li>
          <li className="dl-plat dl-plat-live">
            <LinuxIcon size={22} />
            <span>
              <b>Linux</b>
              <small>x86-64</small>
            </span>
            <span className="dl-plat-links">
              <a href={DOWNLOAD_LINKS.appImage} rel="noreferrer">AppImage</a>
              <a href={DOWNLOAD_LINKS.deb} rel="noreferrer">deb</a>
              <a href={DOWNLOAD_LINKS.rpm} rel="noreferrer">rpm</a>
            </span>
          </li>
        </ul>
      </div>

      <div className="dl-feats">
        <div className="dl-feat reveal">
          <span className="dl-feat-ic">
            <Icon.search />
          </span>
          <h4>Finds your worlds</h4>
          <p>Every launcher is scanned on startup. Once a world is rendered, its card shows the real map.</p>
        </div>
        <div className="dl-feat reveal">
          <span className="dl-feat-ic">
            <Icon.cpu />
          </span>
          <h4>Sized to your PC</h4>
          <p>Balanced mode fits the render to your CPU and memory. Maximum uses every thread.</p>
        </div>
        <div className="dl-feat reveal">
          <span className="dl-feat-ic">
            <Icon.slice />
          </span>
          <h4>Caves included</h4>
          <p>Every desktop render keeps the caves. Press C and drag the depth gauge down to bedrock.</p>
        </div>
      </div>
    </section>
  );
}
