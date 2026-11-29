// The live-players showcase: a looping capture of people walking a real map,
// and a still of the roster with one of them being followed. Both are recorded
// from the viewer against the same demo world the live map streams.

import { useEffect, useRef } from 'react';
import playersVideo from './assets/players-live.webm';
import playersPoster from './assets/players-poster.jpg';
import playersPanel from './assets/players-panel.jpg';
import { GITHUB } from './ui.js';

export function PlayerShowcase() {
  // The capture is ~7 MB — don't fetch it with the page. The poster holds the
  // frame until the section scrolls into view, then the loop starts (and
  // pauses again off-screen).
  const videoRef = useRef<HTMLVideoElement>(null);
  useEffect(() => {
    const el = videoRef.current;
    if (!el || !('IntersectionObserver' in window)) return;
    const io = new IntersectionObserver(
      ([entry]) => {
        if (!entry) return;
        if (entry.isIntersecting) void el.play().catch(() => {});
        else el.pause();
      },
      { threshold: 0.25 },
    );
    io.observe(el);
    return () => io.disconnect();
  }, []);

  return (
    <section className="players" id="players">
      <p className="kicker reveal">Live players</p>
      <h2 className="reveal">
        See <em>who&apos;s online</em>
      </h2>
      <p className="lede reveal">Players appear as their actual models, walking around the map as they play.</p>

      <figure className="players-video reveal">
        <div className="viewport-frame">
          <video ref={videoRef} src={playersVideo} poster={playersPoster} preload="none" muted loop playsInline />
        </div>
        <figcaption>Recorded in the viewer, on the same world as the live demo.</figcaption>
      </figure>

      <div className="players-row reveal">
        <figure className="players-shot">
          <img
            src={playersPanel}
            alt="The Vantage map with five players on it: a roster panel on the left, and one player followed by the camera with a highlighted name tag"
            loading="lazy"
            width={1280}
            height={720}
          />
          <figcaption>Click a name to fly there. Pin someone and the camera follows them.</figcaption>
        </figure>
        <div className="players-notes">
          <h3>No plugin required</h3>
          <pre>
            <code>
              <span className="p">$</span> vantage server {'<world>'} --players-file /run/players.json
            </code>
          </pre>
          <ul>
            <li>
              Your server writes a small JSON file and Vantage draws it. If you run BlueMap, point Vantage at the file
              BlueMap already writes.
            </li>
            <li>
              With no integration at all, Vantage reads last-known positions from the save and shows them faded, with
              when each player was last seen.
            </li>
            <li>Tiles near players render first, so the map is ready where people are.</li>
            <li>
              Skins are generated from each player&apos;s ID by default, so no outside skin service sees who is
              online.
            </li>
          </ul>
          <a href={`${GITHUB}/blob/main/docs/players.md`} rel="noreferrer">
            How live players work ↗
          </a>
        </div>
      </div>
    </section>
  );
}
