// The live hero: the real viewer streaming the demo world behind the headline,
// turning slowly. It is decoration, so it takes no input (the page keeps its
// scroll and keys), loads a small ring of tiles, and tells the landing page
// once that terrain has streamed in, so it can fade in over the still render.

import { useEffect, useMemo } from 'react';
import { useVantage, VantageViewer } from 'vantage-mc/react';
import { DEMO_MANIFEST } from './App.js';

/** The same coastline the still render shows, so the crossfade is seamless. */
export const HERO_VIEW = '#@120,68,90,90,2.4,1.05';

/** Radians per millisecond: one full turn takes a little under four minutes. */
const SPIN = 0.000028;

function Orbit({ onReady }: { onReady: () => void }) {
  const { viewer, status } = useVantage();

  // Decoration only: the page keeps its keyboard scrolling and wheel.
  useEffect(() => {
    if (viewer) viewer.controls.enabled = false;
  }, [viewer]);

  useEffect(() => {
    if (!viewer || status !== 'ready') return;
    viewer.applyViewHash(HERO_VIEW);

    // Fade in once terrain has streamed in: when the nearby tiles settle, or
    // a few seconds after the first geometry on a slow machine. With no
    // terrain at all, the still render simply stays.
    let reveal = 0;
    let firstGeometry = 0;
    const offStats = viewer.on('stats', (s) => {
      if (reveal < 0 || s.triangleCount === 0) return;
      firstGeometry ||= performance.now();
      const wait = s.loading > 0 ? Math.max(0, 3000 - (performance.now() - firstGeometry)) : 300;
      window.clearTimeout(reveal);
      reveal = window.setTimeout(() => {
        reveal = -1;
        onReady();
      }, wait);
    });

    // Turn only while the hero is on screen and the tab is visible.
    let onScreen = true;
    const io = new IntersectionObserver(([e]) => (onScreen = e?.isIntersecting ?? true));
    const canvas = document.querySelector('.hero-live canvas');
    if (canvas) io.observe(canvas);

    let raf = 0;
    let last = performance.now();
    const tick = (now: number) => {
      const dt = Math.min(now - last, 50);
      last = now;
      if (onScreen && !document.hidden) {
        viewer.controls.rotation += dt * SPIN;
        viewer.invalidate();
      }
      raf = requestAnimationFrame(tick);
    };
    raf = requestAnimationFrame(tick);
    return () => {
      offStats();
      io.disconnect();
      if (reveal > 0) window.clearTimeout(reveal);
      cancelAnimationFrame(raf);
    };
  }, [viewer, status, onReady]);

  return null;
}

export function HeroWorld({ onReady }: { onReady: () => void }) {
  const streaming = useMemo(() => ({ viewDistance: 320, maxTiles: 28 }), []);
  return (
    <VantageViewer
      world={DEMO_MANIFEST}
      streaming={streaming}
      urlState={false}
      players={{ enabled: false }}
      loading={<span />}
      errorFallback={() => <span />}
    >
      <Orbit onReady={onReady} />
    </VantageViewer>
  );
}
