// Full-screen viewer mode — the real vantage-mc React components, exactly as a
// consumer would mount them, plus a thin site chrome (back button, world label,
// controls legend).

import { useEffect, useMemo, useState } from 'react';
import {
  BiomeLayer,
  DepthSlider,
  DimensionPicker,
  LightPanel,
  MapNav,
  Reticle,
  SettingsPanel,
  useVantage,
  VantageViewer,
} from 'vantage-mc/react';

function Chrome({ label, onExit }: { label: string; onExit: () => void }) {
  const { viewer, status, error } = useVantage();
  const [flying, setFlying] = useState(false);
  useEffect(() => {
    if (!viewer) return;
    setFlying(viewer.isFlying);
    return viewer.on('mode', ({ fly }) => setFlying(fly));
  }, [viewer]);

  return (
    <>
      <div className="viewer-chrome vtg-glass">
        <button className="viewer-back" onClick={onExit} title="Back to the site">
          ← <span className="viewer-wordmark">vantage</span>
        </button>
        <span className="viewer-label" title={label}>
          {label}
        </span>
      </div>
      {status === 'ready' && (
        <div className="viewer-legend vtg-glass">
          {flying ? (
            <>
              <b>WASD</b> fly · <b>Space/Shift</b> up·down · <b>mouse</b> look · <b>Esc</b> exit
            </>
          ) : (
            <>
              <b>drag</b> pan · <b>right-drag</b> orbit · <b>scroll</b> zoom · <b>B</b> biomes · <b>C</b> caves
            </>
          )}
        </div>
      )}
      {status === 'error' && error && (
        <div className="viewer-error vtg-glass">
          <p>{error.message}</p>
          <button onClick={onExit}>← back to the site</button>
        </div>
      )}
    </>
  );
}

/** Live media-query match, so rotating a phone or spanning a foldable
 *  switches layouts without a reload. */
function useMedia(query: string): boolean {
  const [match, setMatch] = useState(() => window.matchMedia(query).matches);
  useEffect(() => {
    const mq = window.matchMedia(query);
    const on = () => setMatch(mq.matches);
    mq.addEventListener('change', on);
    return () => mq.removeEventListener('change', on);
  }, [query]);
  return match;
}

const SHEET_TABS = [
  { id: 'biomes', label: 'Biomes' },
  { id: 'light', label: 'Lighting' },
  { id: 'quality', label: 'Quality' },
] as const;
type SheetTab = (typeof SHEET_TABS)[number]['id'];

/** Phones and single foldable screens: one "map options" button opens a bottom
 *  sheet holding the biome legend, lighting and quality, one at a time, so the
 *  map keeps the whole screen. */
function OptionsSheet() {
  const [open, setOpen] = useState(false);
  const [tab, setTab] = useState<SheetTab>('biomes');
  useEffect(() => {
    if (!open) return;
    const onKey = (e: KeyboardEvent) => e.key === 'Escape' && setOpen(false);
    window.addEventListener('keydown', onKey);
    return () => window.removeEventListener('keydown', onKey);
  }, [open]);

  return (
    <>
      <button
        type="button"
        className="viewer-options vtg-glass"
        aria-label="Map options"
        aria-expanded={open}
        onClick={() => setOpen((o) => !o)}
      >
        <svg viewBox="0 0 24 24" width="18" height="18" fill="none" stroke="currentColor" strokeWidth="2" strokeLinecap="round" aria-hidden="true">
          <path d="M4 7h10M18 7h2M4 17h4M12 17h8" />
          <circle cx="16" cy="7" r="2" />
          <circle cx="10" cy="17" r="2" />
        </svg>
      </button>
      {open && (
        <>
          <div className="viewer-sheet-backdrop" onClick={() => setOpen(false)} />
          <div className="viewer-sheet vtg-glass" role="dialog" aria-label="Map options">
            <div className="viewer-sheet-head">
              <div className="viewer-sheet-tabs" role="tablist">
                {SHEET_TABS.map((t) => (
                  <button
                    key={t.id}
                    type="button"
                    role="tab"
                    aria-selected={tab === t.id}
                    className={tab === t.id ? 'on' : undefined}
                    onClick={() => setTab(t.id)}
                  >
                    {t.label}
                  </button>
                ))}
              </div>
              <button type="button" className="viewer-sheet-close" aria-label="Close" onClick={() => setOpen(false)}>
                ✕
              </button>
            </div>
            <div className="viewer-sheet-body">
              {tab === 'biomes' && <BiomeLayer legend hover={false} />}
              {tab === 'light' && <LightPanel defaultCollapsed={false} />}
              {tab === 'quality' && <SettingsPanel defaultCollapsed={false} />}
            </div>
          </div>
        </>
      )}
    </>
  );
}

export function ViewerApp({ world, label, onExit }: { world: string; label: string; onExit: () => void }) {
  // First paint fast on the public site: a lighter ring than the library
  // default, live-tunable from the settings panel once you're in.
  const streaming = useMemo(() => ({ viewDistance: 512, maxTiles: 80 }), []);
  const compact = useMedia('(max-width: 760px)');
  return (
    <div className="viewer-shell">
      <VantageViewer world={world} streaming={streaming}>
        <Chrome label={label} onExit={onExit} />
        <Reticle />
        <DimensionPicker />
        {compact ? (
          <OptionsSheet />
        ) : (
          <>
            <BiomeLayer legend hover />
            <LightPanel />
            <SettingsPanel />
          </>
        )}
        <MapNav />
        <DepthSlider />
      </VantageViewer>
    </div>
  );
}
