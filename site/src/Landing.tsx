import { lazy, Suspense, useCallback, useEffect, useState } from 'react';
import heroShot from './assets/render-hero.webp';
import biomesShot from './assets/render-biomes.webp';
import { DEMO_MANIFEST } from './App.js';
import { RaceReplay } from './RaceReplay.js';
import { CaveReveal } from './CaveReveal.js';
import { PlayerShowcase } from './PlayerShowcase.js';
import { DesktopShowcase } from './DesktopShowcase.js';
import { BEACON, DOWNLOADS, GITHUB, GitHubIcon, Icon, Mark, STUDIO, useReveal, Wordmark } from './ui.js';

const SERVER = './server/';

// The live hero pulls in three.js (shared with the full viewer chunk), so it
// only loads where it will look good and cost little: a large screen with a
// mouse, motion allowed, WebGL2, and no data-saver.
const HeroWorld = lazy(() => import('./HeroWorld.js').then((m) => ({ default: m.HeroWorld })));

function liveHeroAllowed(): boolean {
  if (!window.matchMedia('(min-width: 900px) and (pointer: fine)').matches) return false;
  if (window.matchMedia('(prefers-reduced-motion: reduce)').matches) return false;
  const conn = (navigator as Navigator & { connection?: { saveData?: boolean } }).connection;
  if (conn?.saveData) return false;
  try {
    return Boolean(document.createElement('canvas').getContext('webgl2'));
  } catch {
    return false;
  }
}

const FEATURES = [
  {
    icon: <Icon.zoom />,
    title: 'The whole world, any zoom',
    body: 'Zoom out until everything you have explored fits on one screen. There is no fog wall.',
  },
  {
    icon: <Icon.gauge />,
    title: 'Smooth in the browser',
    body: 'Tiles decode on the GPU, so panning stays smooth even at 16 million triangles.',
  },
  {
    icon: <Icon.folder />,
    title: 'A map is a folder',
    body: 'The output is static files. Host it on any web server, S3 bucket or Pages site.',
  },
  {
    icon: <Icon.link />,
    title: 'Every view is a link',
    body: 'The camera position lives in the URL. Copy it and the other person sees exactly what you see.',
  },
  {
    icon: <Icon.portal />,
    title: 'Nether and End too',
    body: 'All three dimensions in one viewer. The Nether renders with its roof taken off.',
  },
  {
    icon: <Icon.layers />,
    title: 'Biomes, light and flight',
    body: 'Press B for the biome layer, change the time of day, or fly through the world with WASD.',
  },
];

export function Landing({ onDemo }: { onDemo: () => void }) {
  const root = useReveal<HTMLDivElement>();
  const [demoReady, setDemoReady] = useState<boolean | null>(null);
  const [scrolled, setScrolled] = useState(false);
  const [live, setLive] = useState(false);
  const [liveReady, setLiveReady] = useState(false);
  const onLiveReady = useCallback(() => setLiveReady(true), []);

  // Start the live hero once the page itself has finished loading.
  useEffect(() => {
    if (!demoReady || !liveHeroAllowed()) return;
    const start = () => window.setTimeout(() => setLive(true), 400);
    if (document.readyState === 'complete') {
      const id = start();
      return () => window.clearTimeout(id);
    }
    let id = 0;
    const onLoad = () => (id = start());
    window.addEventListener('load', onLoad, { once: true });
    return () => {
      window.removeEventListener('load', onLoad);
      window.clearTimeout(id);
    };
  }, [demoReady]);

  // The demo render is deployed next to the site (and rendered locally with
  // `just site-demo`). Probe for it so a checkout without one degrades
  // gracefully instead of 404ing.
  useEffect(() => {
    fetch(DEMO_MANIFEST, { method: 'HEAD' }).then(
      (r) => setDemoReady(r.ok),
      () => setDemoReady(false),
    );
  }, []);

  useEffect(() => {
    const onScroll = () => setScrolled(window.scrollY > 8);
    onScroll();
    window.addEventListener('scroll', onScroll, { passive: true });
    return () => window.removeEventListener('scroll', onScroll);
  }, []);

  return (
    <div className="landing" ref={root}>
      <div className="glow" aria-hidden="true" />

      <nav className={scrolled ? 'nav nav-scrolled' : 'nav'}>
        <Wordmark href="./" />
        <div className="nav-links">
          <a href="#desktop">Download</a>
          <a href="#caves">Caves</a>
          <a href="#players">Players</a>
          <a href="#numbers">Benchmark</a>
          <a href={SERVER}>Servers</a>
        </div>
        <a className="nav-cta" href={GITHUB} rel="noreferrer">
          <GitHubIcon />
          GitHub
        </a>
      </nav>

      <header className="hero">
        <div className="hero-media" aria-hidden="true">
          <img className="hero-still" src={heroShot} alt="" width={1920} height={1080} fetchPriority="high" />
          {live && (
            <div className={liveReady ? 'hero-live hero-live-on' : 'hero-live'}>
              <Suspense fallback={null}>
                <HeroWorld onReady={onLiveReady} />
              </Suspense>
            </div>
          )}
          <div className="hero-scrim" />
        </div>

        <div className="hero-inner">
          <p className="badge reveal">
            <span className="badge-dot" aria-hidden="true" />
            Free and open source · Java Edition
          </p>
          <h1 className="hero-title reveal">
            Your Minecraft world, mapped <em>in seconds</em>
          </h1>
          <p className="hero-sub reveal">
            Vantage turns a Java save into a 3D map you can explore in any browser. It runs on your computer, so your
            world is never uploaded.
          </p>

          <div className="hero-ctas reveal">
            <button className="cta cta-primary" onClick={onDemo} disabled={demoReady === false}>
              Explore the demo world
              <Icon.arrow size={17} className="cta-arrow" />
            </button>
            <a className="cta cta-ghost" href="#desktop">
              <Icon.download size={17} />
              Download
            </a>
          </div>
          {demoReady === false && (
            <p className="hero-note">
              (demo tiles aren&apos;t rendered in this checkout: run <code>just site-demo</code>)
            </p>
          )}
        </div>

        <p className="hero-tag">
          {liveReady ? (
            <>
              <span className="hero-tag-dot" aria-hidden="true" /> Live: the demo world, rendering in your browser
            </>
          ) : (
            'The demo world, rendered by Vantage'
          )}
        </p>
      </header>

      <dl className="stats reveal">
        <div>
          <dd>~4 s</dd>
          <dt>for 7,000 chunks on a desktop</dt>
        </div>
        <div>
          <dd>3 dimensions</dd>
          <dt>in one viewer</dt>
        </div>
        <div>
          <dd>~24× smaller</dd>
          <dt>than raw geometry</dt>
        </div>
        <div>
          <dd>0 uploads</dd>
          <dt>it all runs locally</dt>
        </div>
      </dl>

      <DesktopShowcase />

      <CaveReveal />

      <PlayerShowcase />

      <section className="numbers" id="numbers">
        <p className="kicker reveal">Benchmark</p>
        <h2 className="reveal">Measured, side by side</h2>
        <p className="lede reveal">
          The replay is a real 7,225-chunk save on a 16-thread desktop, against BlueMap 5.22. The table is a
          controlled run of the latest versions of both.
        </p>
        <RaceReplay />
        <div className="compare reveal">
          <table>
            <thead>
              <tr>
                <th />
                <th className="compare-vantage">Vantage 0.15.4</th>
                <th>BlueMap 5.29 CLI</th>
              </tr>
            </thead>
            <tbody>
              <tr>
                <th>Full render, start to finish</th>
                <td className="compare-vantage compare-win">
                  8.8 s <span className="compare-chip">at least 7× faster</span>
                </td>
                <td>5.4–6.0 min</td>
              </tr>
              <tr>
                <th>Peak memory</th>
                <td className="compare-vantage compare-win">
                  ~465 MiB <span className="compare-chip">~40% less</span>
                </td>
                <td>~800 MiB</td>
              </tr>
              <tr>
                <th>Map size on disk</th>
                <td className="compare-vantage compare-win">
                  68 MB <span className="compare-chip">2.8–5× smaller</span>
                </td>
                <td>343 MB</td>
              </tr>
              <tr>
                <th>Runtime</th>
                <td className="compare-vantage compare-win">
                  one native binary <span className="compare-chip">no Java</span>
                </td>
                <td>Java 25 JVM</td>
              </tr>
              <tr>
                <th>Hosting</th>
                <td className="compare-vantage">static files</td>
                <td>static files or bundled server</td>
              </tr>
            </tbody>
          </table>
          <p className="compare-note">
            Measured with Vantage 0.15.4 and BlueMap 5.29 on a 4-core cloud VM: a generated 7,225-chunk world, all
            three dimensions, 4 render threads each, default settings, assets cached, output wiped between runs.
            Generated worlds favor Vantage more than played ones: on a real 7,225-chunk save (16-thread desktop,
            BlueMap 5.22) the gap was 7× faster and 2.8× smaller. BlueMap is excellent software.{' '}
            <a href={`${GITHUB}/blob/main/docs/benchmarks/README.md`} rel="noreferrer">
              Method and scripts are in the repo
            </a>
            .
          </p>
        </div>
      </section>

      <section className="features" id="features">
        <p className="kicker reveal">Details</p>
        <h2 className="reveal">Everything else it does</h2>
        <figure className="feature-shot reveal">
          <img
            src={biomesShot}
            alt="The biome layer: terrain painted by biome, with a clickable legend listing each biome's share of the world"
            width={1600}
            height={900}
            loading="lazy"
          />
          <figcaption>The biome layer. Click a legend row to highlight it, or hover the map to identify one.</figcaption>
        </figure>
        <div className="feature-grid">
          {FEATURES.map((f) => (
            <article className="feature reveal" key={f.title}>
              <span className="feature-icon">{f.icon}</span>
              <h3>{f.title}</h3>
              <p>{f.body}</p>
            </article>
          ))}
        </div>
      </section>

      <section className="how" id="how">
        <p className="kicker reveal">Command line</p>
        <h2 className="reveal">Prefer a terminal?</h2>
        <ol className="steps">
          <li className="reveal">
            <h3>Download</h3>
            <pre>
              <code>
                <span className="p">$</span> curl -sL{' '}
                {`${DOWNLOADS.replace('https://', '')}/vantage/latest/vantage-x86_64-linux.tar.gz`} | tar xz
              </code>
            </pre>
            <p>
              One small binary for Linux, macOS and Windows, with no Java or installer.{' '}
              <a href={`${DOWNLOADS}/#vantage`} rel="noreferrer">
                All platforms
              </a>
            </p>
          </li>
          <li className="reveal">
            <h3>Render</h3>
            <pre>
              <code>
                <span className="p">$</span> vantage render &quot;$HOME/.minecraft/saves/My World&quot; --out my-map
              </code>
            </pre>
            <p>Textures come from your Minecraft install. Every dimension is rendered, and the save is never modified.</p>
          </li>
          <li className="reveal">
            <h3>Open or share</h3>
            <pre>
              <code>
                <span className="p">$</span> vantage serve my-map --open
              </code>
            </pre>
            <p>
              Or upload the folder to any static host, or embed the <code>&lt;VantageViewer&gt;</code> React
              component in your own site.
            </p>
          </li>
        </ol>
      </section>

      <section className="server-home" id="multiplayer">
        <div className="server-home-copy reveal">
          <p className="kicker">For servers</p>
          <h2>Put your server&apos;s map online</h2>
          <p className="lede">
            <code>vantage server</code> runs next to a Java server and keeps a live map of its world. It only reads
            the save, and your existing login decides who can see it.
          </p>
          <div className="server-home-actions">
            <a className="cta cta-primary" href={SERVER}>
              How Vantage Server works <Icon.arrow size={17} className="cta-arrow" />
            </a>
            <a href={`${GITHUB}/blob/main/docs/server.md`} rel="noreferrer">
              Setup guide ↗
            </a>
          </div>
        </div>
        <div className="server-home-flow reveal" aria-label="How a server map is served">
          <div>
            <small>01</small>
            <strong>Server world</strong>
            <span>region files on disk</span>
          </div>
          <b aria-hidden="true">→</b>
          <div className="server-home-active">
            <small>02</small>
            <strong>Vantage</strong>
            <span>renders tiles as players look</span>
          </div>
          <b aria-hidden="true">→</b>
          <div>
            <small>03</small>
            <strong>Your site or launcher</strong>
            <span>checks who is allowed in</span>
          </div>
        </div>
      </section>

      <footer className="footer">
        <div className="footer-main">
          <div className="footer-brand">
            <Mark size={18} /> <strong>vantage</strong>
            <span className="footer-license">MIT licensed</span>
          </div>
          <div className="footer-links">
            <a href={GITHUB} rel="noreferrer">
              GitHub
            </a>
            <a href={`${GITHUB}#quick-start`} rel="noreferrer">
              Quick start
            </a>
            <a href={SERVER}>Vantage Server</a>
            <a href={`${GITHUB}/issues`} rel="noreferrer">
              Issues
            </a>
            <a href={BEACON} rel="noreferrer">
              Beacon
            </a>
          </div>
        </div>
        <div className="footer-studio">
          Part of{' '}
          <a href={BEACON} rel="noreferrer">
            Beacon
          </a>
          , made by{' '}
          <a href={STUDIO} rel="noreferrer">
            Thoughts on Things
          </a>
          . Questions and bug reports go to{' '}
          <a href={`${GITHUB}/issues`} rel="noreferrer">
            issues
          </a>{' '}
          or{' '}
          <a href={`${GITHUB}/discussions`} rel="noreferrer">
            discussions
          </a>
          .
        </div>
        <div className="footer-fine">
          Not an official Minecraft product. Not approved by or associated with Mojang or Microsoft.
        </div>
      </footer>
    </div>
  );
}
