// The live hero: the real viewer streaming the demo world behind the headline,
// turning slowly. It is decoration, so it takes no input (the page keeps its
// scroll), loads a small ring of tiles, and tells the landing page when it has
// something worth fading in over the still render.

import { useEffect, useMemo } from 'react';
import { useVantage, VantageViewer } from 'vantage-mc/react';
import { DEMO_MANIFEST } from './App.js';

/** The same coastline the still render shows, so the crossfade is seamless. */
export const HERO_VIEW = '#@120,68,90,90,2.4,1.05';

/** Radians per millisecond: one full turn takes a little under four minutes. */
const SPIN = 0.000028;

function Orbit({ onReady }: { onReady: () => void }) {
  const { viewer, status } = useVantage();

  useEffect(() => {
    if (!viewer || status !== 'ready') return;
    viewer.applyViewHash(HERO_VIEW);
    // Give the nearest tiles a moment to stream in before showing anything.
    const reveal = window.setTimeout(onReady, 2200);
    let raf = 0;
    let last = performance.now();
    const tick = (now: number) => {
      const dt = Math.min(now - last, 50);
      last = now;
      if (!document.hidden) {
        viewer.controls.rotation += dt * SPIN;
        viewer.invalidate();
      }
      raf = requestAnimationFrame(tick);
    };
    raf = requestAnimationFrame(tick);
    return () => {
      window.clearTimeout(reveal);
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
