import { useEffect, useState } from 'react';
import heroShot from './assets/render-hero.webp';
import { GITHUB, Mark, useReveal, Wordmark } from './ui.js';

const SERVER_DOCS = `${GITHUB}/blob/main/docs/server.md`;
const OPENAPI = `${GITHUB}/blob/main/docs/server-openapi.json`;

function CodeBlock({ children, label }: { children: string; label: string }) {
  return (
    <div className="server-code">
      <div className="server-code-head">
        <span>{label}</span>
        <span aria-hidden="true">read only</span>
      </div>
      <pre><code>{children}</code></pre>
    </div>
  );
}

const ENDPOINTS = [
  ['GET', '/.well-known/vantage', 'public', 'Protocol version, API root, OpenAPI link and auth mode.'],
  ['GET', '/v1/health', 'public', 'Liveness check.'],
  ['GET', '/v1/openapi.json', 'public', 'The OpenAPI 3.1 contract.'],
  ['GET', '/v1/worlds', 'protected', 'Worlds this sidecar exposes.'],
  ['GET', '/v1/worlds/default/manifest.json', 'protected', 'Tile catalog, render progress and per-tile revisions.'],
  ['GET', '/v1/worlds/default/terrain.vtexarr', 'protected', 'The texture array tiles draw from. Append-only.'],
  ['GET', '/v1/worlds/default/tiles/t.X.Z.vtile', 'protected', 'Geometry for one tile, from cache or rendered on request.'],
  ['GET', '/v1/worlds/default/players.json', 'protected', 'Live player list, if the host provides one.'],
] as const;

export function ServerPage() {
  const root = useReveal<HTMLDivElement>();
  const [scrolled, setScrolled] = useState(false);

  useEffect(() => {
    const onScroll = () => setScrolled(window.scrollY > 8);
    onScroll();
    window.addEventListener('scroll', onScroll, { passive: true });
    return () => window.removeEventListener('scroll', onScroll);
  }, []);

  return (
    <div className="server-page" ref={root}>
      <div className="server-glow" aria-hidden="true" />

      <nav className={scrolled ? 'nav nav-scrolled' : 'nav'} aria-label="Server documentation">
        <Wordmark href="../" />
        <div className="nav-links">
          <a href="#architecture">How it works</a>
          <a href="#integration">Integration</a>
          <a href="#protocol">Protocol</a>
          <a href="#security">Security</a>
          <a href="#deploy">Deploy</a>
        </div>
        <a className="nav-cta" href={SERVER_DOCS} rel="noreferrer">
          Docs ↗
        </a>
      </nav>

      <main>
        <header className="server-hero">
          <div className="server-hero-copy">
            <p className="badge reveal">
              <span className="badge-dot" aria-hidden="true" />
              Vantage Server · protocol v1
            </p>
            <h1 className="server-title reveal">
              Your server&apos;s world,
              <br />
              <em>live in 3D</em>
            </h1>
            <p className="server-sub reveal">
              Run Vantage next to a Minecraft Java server and your players get a 3D map that keeps up with the world.
              Nobody downloads the save, and the server needs no plugin.
            </p>
            <div className="server-actions reveal">
              <a className="cta cta-primary" href="#deploy">
                Run it <span className="cta-arrow" aria-hidden="true">→</span>
              </a>
              <a className="cta cta-ghost" href="#integration">Add it to a launcher</a>
            </div>
            <ul className="server-proof reveal" aria-label="Server properties">
              <li><span /> Read-only access to the world</li>
              <li><span /> Capped CPU and memory</li>
              <li><span /> Your login decides who sees it</li>
            </ul>
          </div>

          <figure className="server-live-card reveal">
            <div className="server-live-head">
              <span><i /> world/default</span>
              <b>continuous</b>
            </div>
            <div className="server-live-map">
              <img src={heroShot} alt="A Minecraft world rendered as a Vantage 3D map" width={1920} height={1080} />
              <div className="server-map-grid" aria-hidden="true" />
              <div className="server-live-status">
                <small>WORLD SNAPSHOT</small>
                <strong>revision f95a…663bd</strong>
                <span>64 tiles · cache warm</span>
              </div>
            </div>
            <div className="server-request-flow" aria-label="Request flow">
              <span>Minecraft save</span><b>→</b><span>Vantage</span><b>→</b><span>host</span><b>→</b><span>player</span>
            </div>
          </figure>
        </header>

        <section className="server-intro" id="architecture">
          <p className="kicker reveal">Why a sidecar</p>
          <h2 className="reveal">The full world only exists on the server</h2>
          <p className="lede reveal">
            Game clients only load the chunks around the player. Vantage runs next to the server instead, reads the
            saved region files, and can map everything anyone has explored.
          </p>
          <div className="server-principles">
            <article className="reveal">
              <span className="server-card-number">01</span>
              <h3>A sidecar, not a plugin</h3>
              <p>Nothing runs on the game&apos;s tick thread. Vanilla and modded Java servers work without gameplay changes.</p>
            </article>
            <article className="reveal">
              <span className="server-card-number">02</span>
              <h3>Renders what people look at</h3>
              <p>The manifest lists every explored tile, but geometry is only built when someone views it.</p>
            </article>
            <article className="reveal">
              <span className="server-card-number">03</span>
              <h3>Your login stays in charge</h3>
              <p>Your host decides who can see a world. Vantage never needs a Microsoft or Minecraft token.</p>
            </article>
          </div>
        </section>

        <section className="integration-section" id="integration">
          <div className="integration-heading reveal">
            <div>
              <p className="kicker">For hosts</p>
              <h2>One login, one private map service</h2>
            </div>
            <a href={SERVER_DOCS} rel="noreferrer">Integration guide ↗</a>
          </div>
          <div className="trust-diagram reveal" aria-label="Host integration trust boundary">
            <div className="trust-node trust-player"><small>PLAYER</small><strong>Game launcher</strong><span>existing player session</span></div>
            <b aria-hidden="true">→</b>
            <div className="trust-node trust-host"><small>AUTH BOUNDARY</small><strong>Host map proxy</strong><span>session + rate policy</span></div>
            <b aria-hidden="true">→</b>
            <div className="trust-node trust-vantage"><small>PRIVATE NETWORK</small><strong>Vantage sidecar</strong><span>internal bearer only</span></div>
            <b aria-hidden="true">→</b>
            <div className="trust-node trust-world"><small>READ ONLY</small><strong>World + cache</strong><span>no remote control</span></div>
          </div>
          <div className="integration-details">
            <ol className="integration-steps reveal">
              <li><span>1</span><p><strong>The host starts Vantage</strong> next to the save, with a cache directory and a private listener.</p></li>
              <li><span>2</span><p><strong>The launcher opens a map route behind its existing session.</strong> Players don&apos;t log in again.</p></li>
              <li><span>3</span><p><strong>The host checks the player</strong>, strips their auth headers and adds its own Vantage token.</p></li>
              <li><span>4</span><p><strong>The viewer streams the map.</strong> Unchanged tiles stay on the GPU and changed ones swap in.</p></li>
            </ol>
            <CodeBlock label="launcher integration">
{`const world = await worldFromHttp(
  \`${'${hostOrigin}'}/map-app/world/manifest.json\`,
  {
    accessToken: hostSession,
    fetch: nativeHttpFetch,
    label: hostLabel,
  },
);

await VantageViewer.mount(container, { world });`}
            </CodeBlock>
          </div>
        </section>

        <section className="protocol-section" id="protocol">
          <div className="protocol-heading reveal">
            <div>
              <p className="kicker">Protocol v1</p>
              <h2>Small enough to read in one sitting</h2>
              <p className="lede">Native launchers, web apps and reverse proxies all use the same few GET endpoints.</p>
            </div>
            <a className="protocol-spec-link" href={OPENAPI} rel="noreferrer">OpenAPI 3.1 ↗</a>
          </div>
          <div className="endpoint-table reveal" role="region" aria-label="Vantage server endpoints" tabIndex={0}>
            <table>
              <thead><tr><th>Method</th><th>Path</th><th>Access</th><th>Purpose</th></tr></thead>
              <tbody>
                {ENDPOINTS.map(([method, path, access, purpose]) => (
                  <tr key={path}>
                    <td><code>{method}</code></td>
                    <td><code>{path}</code></td>
                    <td><span className={`access-chip access-${access}`}>{access}</span></td>
                    <td>{purpose}</td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
          <div className="protocol-notes reveal">
            <p><strong><code>HEAD</code> never starts a render.</strong> It answers from file metadata when the tile is cached.</p>
            <p><strong>Tile revisions are opaque strings.</strong> Clients re-fetch only the tiles whose revision changed.</p>
            <p><strong>One process serves one world for now.</strong> The worlds endpoint already returns a list, so more can come later.</p>
            <p><strong>Player positions come from you.</strong> Vantage serves the file your server writes (a superset of BlueMap&apos;s <code>live/players.json</code>) and draws each player as a model.</p>
          </div>
        </section>

        <section className="server-engine" id="security">
          <p className="kicker reveal">Under load</p>
          <h2 className="reveal">Fast, and careful by default</h2>
          <div className="engine-grid">
            <article className="engine-card engine-wide reveal">
              <div><span className="engine-pulse" />CONTINUOUS SNAPSHOTS</div>
              <h3>A changed world isn&apos;t a full re-render</h3>
              <p>A cheap metadata fingerprint decides when to rescan. Each tile&apos;s revision depends only on the region files it overlaps, plus a thin border for seams.</p>
              <dl><div><dt>unchanged scan</dt><dd>metadata only</dd></div><div><dt>tile revision</dt><dd>usually 1–4 regions</dd></div><div><dt>cache write</dt><dd>atomic replace</dd></div></dl>
            </article>
            <article className="engine-card reveal">
              <div>BOUNDED WORK</div>
              <h3>No request stampede</h3>
              <p>Requests for the same tile share one render. Memory and thread limits cap the expensive work, and connections have their own ceiling.</p>
            </article>
            <article className="engine-card reveal">
              <div>STRICT SURFACE</div>
              <h3>A map server, not an admin panel</h3>
              <p>GET, HEAD and CORS preflight only. No commands, no save control, no file paths in requests, no player data.</p>
            </article>
            <article className="engine-card reveal">
              <div>SECRET HYGIENE</div>
              <h3>Credentials stay out of URLs</h3>
              <p>The bearer token comes from an environment variable, is kept only as a SHA-256 digest and is compared in constant time. Responses are marked private and uncacheable.</p>
            </article>
            <article className="engine-card reveal">
              <div>BROWSER SAFETY</div>
              <h3>Exact origins, confined artifacts</h3>
              <p>CORS allows exact scheme, host and port pairs. The client rejects absolute, encoded or traversing manifest paths before it sends a credential.</p>
            </article>
          </div>
        </section>

        <section className="deploy-section" id="deploy">
          <div className="deploy-copy deploy-dev reveal">
            <div>
              <p className="kicker">Try it locally</p>
              <h2>Server to viewer in one command</h2>
              <p>Uses the bundled demo world, or any Java save you point it at. It builds everything, makes a local token, starts both services, opens the map and cleans up after.</p>
            </div>
            <CodeBlock label="from the repository root">
{`just server-dev

# real multiplayer save
just server-dev \\
  /srv/minecraft/world

# headless integration proof
just server-smoke`}
            </CodeBlock>
          </div>
          <div className="deploy-copy reveal">
            <p className="kicker">Same machine</p>
            <h2>Private by default</h2>
            <p>When Vantage runs on the same machine as your host, keep it on localhost and let the host serve the public HTTPS route.</p>
            <CodeBlock label="same-host sidecar">
{`vantage server /srv/minecraft/world \\
  --assets /srv/vantage/assets/minecraft \\
  --out /var/cache/vantage/world \\
  --memory 1024 \\
  --threads 8`}
            </CodeBlock>
          </div>
          <div className="deploy-copy reveal">
            <p className="kicker">Separate containers</p>
            <h2>A token on the private hop</h2>
            <p>Vantage won&apos;t listen beyond localhost unless the named environment variable holds a token of at least 32 bytes. TLS still ends at your edge proxy.</p>
            <CodeBlock label="private container network">
{`export VANTAGE_SERVER_TOKEN
VANTAGE_SERVER_TOKEN="$(
  openssl rand -base64 32
)"

vantage server /data/world \\
  --assets /data/assets/minecraft \\
  --out /cache/world \\
  --host 0.0.0.0 \\
  --token-env VANTAGE_SERVER_TOKEN`}
            </CodeBlock>
          </div>
        </section>

        <section className="scope-section">
          <div className="scope-card reveal">
            <p className="kicker">Scope</p>
            <h2>What protocol v1 covers</h2>
            <div className="scope-columns">
              <div><h3>Included</h3><ul><li>Persisted Java Edition overworld terrain</li><li>On-demand textured geometry</li><li>Biome, lighting, and cave-ready data</li><li>Continuous tile replacement after saves</li><li>Live player positions your host supplies</li></ul></div>
              <div><h3>Left out on purpose</h3><ul><li>Inventories, chat, or live game packets</li><li>Reading player positions out of the game itself</li><li>Remote commands, save, start, or stop</li><li>Bedrock Edition worlds</li><li>Public TLS termination inside the sidecar</li></ul></div>
            </div>
          </div>
        </section>

        <section className="server-final">
          <div className="server-final-card reveal">
            <p className="kicker">For launchers</p>
            <h2>Give every server a map</h2>
            <p>If your server host already has a login, Vantage can sit behind it. The protocol is the same for every launcher.</p>
            <div>
              <a className="cta cta-primary" href={SERVER_DOCS} rel="noreferrer">Read the integration guide <span aria-hidden="true">→</span></a>
              <a className="cta cta-ghost" href={GITHUB} rel="noreferrer">View the source</a>
            </div>
          </div>
        </section>
      </main>

      <footer className="footer server-footer">
        <div className="footer-main">
          <div className="footer-brand"><Mark size={18} /> <strong>vantage</strong><span className="footer-license">MIT licensed</span></div>
          <div className="footer-links"><a href="../">Overview</a><a href={SERVER_DOCS} rel="noreferrer">Server guide</a><a href={OPENAPI} rel="noreferrer">OpenAPI</a><a href={GITHUB} rel="noreferrer">GitHub</a></div>
        </div>
        <div className="footer-fine">Not an official Minecraft product. Not approved by or associated with Mojang or Microsoft.</div>
      </footer>
    </div>
  );
}
