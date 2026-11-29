// Full-screen viewer mode — the real vantage-mc React components, exactly as a
// consumer would mount them, plus a thin site chrome (back button, world label,
// controls legend).

import { useEffect, useMemo, useRef, useState } from 'react';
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
  const toggle = useRef<HTMLButtonElement>(null);
  const sheet = useRef<HTMLDivElement>(null);
  const { viewer } = useVantage();

  // The viewer's window key handler would otherwise eat Space on the sheet's
  // buttons and move the covered map with the arrows.
  useEffect(() => {
    if (!open || !viewer) return;
    const was = viewer.controls.enabled;
    viewer.controls.enabled = false;
    return () => {
      viewer.controls.enabled = was;
    };
  }, [open, viewer]);

  // A modal sheet: focus moves in when it opens, Tab stays inside, Escape
  // closes, and focus returns to the options button afterwards.
  useEffect(() => {
    if (!open) return;
    const el = sheet.current!;
    el.querySelector<HTMLElement>('[role=tab][aria-selected=true]')?.focus();
    const onKey = (e: KeyboardEvent) => {
      if (e.key === 'Escape') {
        setOpen(false);
      } else if (e.key === 'Tab') {
        const items = [...el.querySelectorAll<HTMLElement>('button, input, select, [tabindex]:not([tabindex="-1"])')].filter(
          (n) => n.offsetParent !== null && !n.hasAttribute('disabled'),
        );
        const first = items[0];
        const last = items[items.length - 1];
        if (!first || !last) return;
        if (!el.contains(document.activeElement)) {
          e.preventDefault();
          first.focus();
        } else if (e.shiftKey && document.activeElement === first) {
          e.preventDefault();
          last.focus();
        } else if (!e.shiftKey && document.activeElement === last) {
          e.preventDefault();
          first.focus();
        }
      }
    };
    window.addEventListener('keydown', onKey);
    return () => {
      window.removeEventListener('keydown', onKey);
      toggle.current?.focus();
    };
  }, [open]);

  return (
    <>
      <button
        ref={toggle}
        type="button"
        className="viewer-options vtg-glass"
        aria-label="Map options"
        aria-expanded={open}
        aria-haspopup="dialog"
        onClick={() => setOpen((o) => !o)}
      >
        <svg viewBox="0 0 24 24" width="18" height="18" fill="none" stroke="currentColor" strokeWidth="2" strokeLinecap="round" aria-hidden="true">
          <path d="M4 7h10M18 7h2M4 17h4M12 17h8" />
          <circle cx="16" cy="7" r="2" />
          <circle cx="10" cy="17" r="2" />
        </svg>
      </button>
      {/* The panels stay mounted while the sheet is closed or on another tab,
          so the biome selection and the B shortcut keep working. */}
      <div className="viewer-sheet-backdrop" hidden={!open} onClick={() => setOpen(false)} />
      <div ref={sheet} className="viewer-sheet vtg-glass" role="dialog" aria-modal="true" aria-label="Map options" hidden={!open}>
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
          <div role="tabpanel" hidden={tab !== 'biomes'}>
            <BiomeLayer legend hover={false} />
          </div>
          <div role="tabpanel" hidden={tab !== 'light'}>
            <LightPanel defaultCollapsed={false} />
          </div>
          <div role="tabpanel" hidden={tab !== 'quality'}>
            <SettingsPanel defaultCollapsed={false} />
          </div>
        </div>
      </div>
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
