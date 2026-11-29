// Self-injecting styles for the drop-in components, so consumers don't have to
// import a CSS file. Classes are `vtg-` prefixed to avoid collisions; the block
// is injected once per document.
//
// The look is Vantage's own: dark translucent glass over the 3D map. Labels and
// chrome are set in a clean UI sans; data — counts, percentages, coordinates,
// slider values — stays monospace with tabular figures, so numbers stay aligned
// and the tool keeps its technical character without reading as a debug HUD.

const STYLE_ID = 'vantage-styles';

export const CSS = `
.vtg-root {
  position: relative; width: 100%; height: 100%; overflow: hidden;
  background: #0d1015; color-scheme: dark;
  --vtg-sans: system-ui, -apple-system, 'Segoe UI', Roboto, Helvetica, Arial, sans-serif;
  --vtg-mono: ui-monospace, SFMono-Regular, 'SF Mono', Menlo, Consolas, monospace;
  --vtg-accent: #5b9bff;
  --vtg-text: #e6eefb;
  --vtg-muted: #93a9cc;
  --vtg-dim: #6f86ab;
  --vtg-line: rgba(132, 170, 230, 0.16);
}
.vtg-canvas { position: absolute; inset: 0; }
/* Constrain the GL canvas to its container. The renderer keeps a high-res
   drawing buffer (devicePixelRatio × renderScale) via setSize(…, false), which
   leaves the canvas's intrinsic attribute size large; without an explicit
   display size that size leaks into layout and overflows. width/height:100%
   pins the *displayed* size to the container while the buffer stays crisp. */
.vtg-canvas > canvas { display: block; width: 100%; height: 100%; }

.vtg-glass {
  background: linear-gradient(180deg, rgba(18, 24, 35, 0.72), rgba(11, 15, 22, 0.7));
  border: 1px solid rgba(140, 178, 238, 0.18);
  border-radius: 13px;
  backdrop-filter: blur(16px) saturate(1.3);
  -webkit-backdrop-filter: blur(16px) saturate(1.3);
  box-shadow: 0 10px 34px rgba(0, 0, 0, 0.38), inset 0 1px 0 rgba(255, 255, 255, 0.05);
}

.vtg-status {
  position: absolute; inset: 0; display: grid; place-content: center; text-align: center;
  font: 13px var(--vtg-sans); color: var(--vtg-muted); padding: 2rem;
}
.vtg-status.vtg-error { color: #ffb4b4; }

/* --- panels --------------------------------------------------------------- */
.vtg-panel {
  position: absolute; top: 16px; right: 16px; width: 240px; max-height: calc(100% - 32px);
  display: flex; flex-direction: column; overflow: hidden;
  font: 13px/1.45 var(--vtg-sans); color: var(--vtg-text);
  animation: vtg-rise 0.4s cubic-bezier(0.4, 0, 0.2, 1) both;
}
.vtg-panel header {
  padding: 11px 13px; display: flex; align-items: center; gap: 9px;
  user-select: none; flex: none;
}
.vtg-panel:not(.vtg-collapsed) header { border-bottom: 1px solid var(--vtg-line); }
.vtg-panel header.vtg-click { cursor: pointer; }
.vtg-panel header.vtg-click:hover .vtg-title { color: #fff; }
.vtg-chev {
  font-size: 9px; color: var(--vtg-dim); width: 10px; flex: none; text-align: center;
  transition: transform 0.18s ease, color 0.16s;
}
.vtg-panel header.vtg-click:hover .vtg-chev { color: var(--vtg-muted); }
.vtg-title {
  display: flex; align-items: center; gap: 7px;
  font-size: 11px; font-weight: 600; letter-spacing: 0.07em; text-transform: uppercase;
  color: var(--vtg-text); transition: color 0.16s;
}
.vtg-title .vtg-ico { color: var(--vtg-accent); font-size: 12px; opacity: 0.9; }
.vtg-head-extra { margin-left: auto; display: flex; align-items: center; gap: 6px; }
.vtg-body { overflow: hidden; display: flex; flex-direction: column; min-height: 0; }
/* Corner placements for the stock panels (the biome legend keeps the default
   top-right). Classes rather than inline styles, so the phone layout below and
   a consumer's own CSS can move them. */
.vtg-panel-tl { right: auto; left: 16px; width: 216px; }
.vtg-panel-bl { top: auto; right: auto; bottom: 16px; left: 16px; width: 214px; }
.vtg-panel-br { top: auto; bottom: 16px; width: 232px; }

.vtg-toggle {
  font: 600 11px var(--vtg-sans); padding: 3px 12px; border-radius: 999px;
  border: 1px solid rgba(132, 170, 230, 0.38); background: rgba(40, 60, 90, 0.4);
  color: var(--vtg-muted); cursor: pointer;
  transition: background 0.16s, color 0.16s, border-color 0.16s;
}
.vtg-toggle:hover { border-color: rgba(132, 170, 230, 0.7); color: var(--vtg-text); }
.vtg-toggle.vtg-on { background: var(--vtg-accent); border-color: var(--vtg-accent); color: #07101f; }

/* --- biome legend --------------------------------------------------------- */
.vtg-legend { overflow-y: auto; padding: 7px; scrollbar-width: thin; scrollbar-color: rgba(132,170,230,0.3) transparent; }
.vtg-row {
  display: flex; align-items: center; gap: 9px; padding: 5px 8px;
  border-radius: 7px; cursor: pointer; white-space: nowrap;
  transition: background 0.16s, opacity 0.16s, box-shadow 0.16s;
}
.vtg-row:hover { background: rgba(132, 170, 230, 0.12); }
.vtg-row.vtg-sel { background: rgba(91, 155, 255, 0.26); }
.vtg-row.vtg-hover { box-shadow: inset 0 0 0 1px rgba(143, 182, 232, 0.75); }
.vtg-row.vtg-dim { opacity: 0.34; }
.vtg-chip { width: 13px; height: 13px; border-radius: 4px; flex: none; box-shadow: 0 0 0 1px rgba(0, 0, 0, 0.45); }
.vtg-name { overflow: hidden; text-overflow: ellipsis; }
.vtg-pct { margin-left: auto; color: var(--vtg-dim); font: 11px var(--vtg-mono); font-variant-numeric: tabular-nums; }

/* --- player roster -------------------------------------------------------- */
.vtg-players { overflow-y: auto; padding: 7px; scrollbar-width: thin; scrollbar-color: rgba(132,170,230,0.3) transparent; }
.vtg-player { gap: 8px; }
.vtg-player:focus-visible { outline: 2px solid var(--vtg-accent); outline-offset: -2px; }
/* Faces are 8×8 skin pixels blown up: nearest-neighbour keeps them crisp
   instead of turning them into four smudged blobs. */
.vtg-face {
  width: 16px; height: 16px; flex: none; border-radius: 3px;
  image-rendering: pixelated; box-shadow: 0 0 0 1px rgba(0, 0, 0, 0.45);
}
.vtg-face-blank { background: rgba(132, 170, 230, 0.2); }
.vtg-follow {
  flex: none; width: 20px; height: 20px; padding: 3px; margin: -2px -3px -2px 0;
  display: grid; place-items: center; border: none; border-radius: 6px;
  background: transparent; color: var(--vtg-dim); cursor: pointer;
  opacity: 0; transition: opacity 0.16s, color 0.16s, background 0.16s;
}
.vtg-follow svg { width: 100%; height: 100%; }
/* The pin only shows on the row you are pointing at — or permanently, once it
   is the reason the camera is where it is. */
.vtg-player:hover .vtg-follow, .vtg-player:focus-within .vtg-follow, .vtg-follow.vtg-on { opacity: 1; }
.vtg-follow:hover { color: var(--vtg-text); background: rgba(132, 170, 230, 0.18); }
.vtg-follow.vtg-on { color: var(--vtg-accent); }

/* --- segmented toggle (render mode) --------------------------------------- */
.vtg-seg { display: flex; gap: 2px; padding: 2px; border-radius: 999px; background: rgba(40, 60, 90, 0.4); border: 1px solid rgba(132, 170, 230, 0.28); }
.vtg-seg button {
  font: 600 10px var(--vtg-sans); letter-spacing: 0.04em; text-transform: uppercase;
  padding: 3px 10px; border-radius: 999px; border: none; background: transparent; color: var(--vtg-muted);
  cursor: pointer; transition: background 0.16s, color 0.16s;
}
.vtg-seg button:hover { color: var(--vtg-text); }
.vtg-seg button.vtg-seg-on { background: var(--vtg-accent); color: #07101f; }
.vtg-seg-full { display: flex; }
.vtg-seg-full button { flex: 1; text-align: center; padding: 4px 0; }

/* --- sliders -------------------------------------------------------------- */
.vtg-sliders { padding: 13px; display: flex; flex-direction: column; gap: 13px; overflow-y: auto; scrollbar-width: thin; scrollbar-color: rgba(132,170,230,0.3) transparent; }
.vtg-slider { display: flex; flex-direction: column; gap: 7px; cursor: pointer; }
.vtg-slider-row { display: flex; justify-content: space-between; align-items: baseline; color: var(--vtg-muted); font-size: 12px; }
.vtg-slider-row b { color: var(--vtg-text); font: 600 11px var(--vtg-mono); font-variant-numeric: tabular-nums; }
.vtg-slider input[type=range] {
  -webkit-appearance: none; appearance: none; width: 100%; height: 4px; border-radius: 2px;
  background: rgba(132, 170, 230, 0.25); outline: none; cursor: pointer;
}
.vtg-slider input[type=range]::-webkit-slider-thumb {
  -webkit-appearance: none; appearance: none; width: 14px; height: 14px; border-radius: 50%;
  background: var(--vtg-accent); cursor: pointer; box-shadow: 0 0 0 1px rgba(0, 0, 0, 0.4);
  transition: transform 0.12s;
}
.vtg-slider input[type=range]::-webkit-slider-thumb:hover { transform: scale(1.18); }
.vtg-slider input[type=range]::-moz-range-thumb {
  width: 14px; height: 14px; border: none; border-radius: 50%; background: var(--vtg-accent);
  cursor: pointer; box-shadow: 0 0 0 1px rgba(0, 0, 0, 0.4);
}

/* --- hover-to-identify tooltip -------------------------------------------- */
.vtg-tip {
  position: fixed; display: flex; align-items: center; gap: 8px;
  padding: 6px 10px; pointer-events: none; z-index: 10;
  font: 12px/1 var(--vtg-sans); color: var(--vtg-text);
  background: rgba(13, 17, 25, 0.88); border: 1px solid var(--vtg-line); border-radius: 8px;
  backdrop-filter: blur(8px); -webkit-backdrop-filter: blur(8px);
}
.vtg-tip .vtg-chip { width: 12px; height: 12px; border-radius: 3px; }

/* --- navigation cluster (compass · zoom · home · coords) ------------------ */
.vtg-nav {
  position: absolute; left: 50%; bottom: 16px; transform: translateX(-50%);
  display: flex; align-items: center; gap: 6px; padding: 6px;
  /* On a phone the cluster is wider than the screen; it scrolls inside its own
     glass rather than running off the edge. */
  max-width: calc(100% - 32px); overflow-x: auto; scrollbar-width: none;
  animation: vtg-rise 0.4s cubic-bezier(0.4, 0, 0.2, 1) both;
}
.vtg-nav::-webkit-scrollbar { display: none; }
.vtg-navbtn {
  width: 30px; height: 30px; flex: none; display: grid; place-items: center;
  border-radius: 9px; border: 1px solid transparent; background: transparent;
  color: var(--vtg-muted); cursor: pointer; padding: 0;
  transition: background 0.15s, color 0.15s, border-color 0.15s;
}
.vtg-navbtn:hover { background: rgba(132, 170, 230, 0.14); color: var(--vtg-text); border-color: var(--vtg-line); }
.vtg-navbtn:active { background: rgba(91, 155, 255, 0.26); }
.vtg-navbtn svg { width: 16px; height: 16px; display: block; }
.vtg-navbtn-text { width: auto; min-width: 30px; padding: 0 8px; font: 700 11px var(--vtg-mono); letter-spacing: 0.03em; }
.vtg-navbtn.vtg-on { background: var(--vtg-accent); border-color: var(--vtg-accent); color: #07101f; }
.vtg-navbtn.vtg-on:hover { background: var(--vtg-accent); color: #07101f; }
.vtg-nav-sep { width: 1px; flex: none; align-self: stretch; margin: 4px 2px; background: var(--vtg-line); }

.vtg-compass {
  position: relative; width: 34px; height: 34px; flex: none; border-radius: 50%;
  border: 1px solid var(--vtg-line); background: rgba(20, 28, 40, 0.5);
  cursor: pointer; display: grid; place-items: center;
  transition: border-color 0.16s, background 0.16s;
}
.vtg-compass:hover { border-color: rgba(132, 170, 230, 0.5); background: rgba(30, 42, 60, 0.6); }
.vtg-compass svg { width: 30px; height: 30px; }
.vtg-compass .vtg-n { fill: #ff6a6a; }
.vtg-compass .vtg-s { fill: #c2d2ee; }
.vtg-compass .vtg-cn { fill: var(--vtg-dim); font: 700 6px var(--vtg-sans); }

.vtg-coords {
  display: flex; align-items: center; gap: 8px; padding: 0 10px 0 6px; flex: none;
  font: 11px var(--vtg-mono); color: var(--vtg-muted); font-variant-numeric: tabular-nums;
  white-space: nowrap;
}
.vtg-coords b { color: var(--vtg-dim); font-weight: 600; margin-right: 1px; }

/* --- cave-view depth gauge ------------------------------------------------- */
.vtg-depth {
  position: absolute; left: 16px; top: 50%; transform: translateY(-50%);
  display: flex; flex-direction: column; align-items: center; gap: 8px;
  padding: 10px 8px; width: 58px;
  animation: vtg-rise-y 0.3s cubic-bezier(0.4, 0, 0.2, 1) both;
}
.vtg-depth-val {
  font: 11px var(--vtg-mono); color: var(--vtg-text); font-variant-numeric: tabular-nums;
  display: flex; flex-direction: column; align-items: center; line-height: 1.3;
}
.vtg-depth-val b { color: var(--vtg-dim); font-weight: 600; font-size: 9px; letter-spacing: 0.08em; }
/* The interactive rail: the thumb and landmark labels hang outside the track,
   so the rail stays unclipped while the track clips its own paint. */
.vtg-depth-rail {
  position: relative; width: 14px; height: min(320px, 38vh);
  cursor: ns-resize; touch-action: none;
}
.vtg-depth-rail:focus-visible { outline: 2px solid var(--vtg-accent); outline-offset: 4px; border-radius: 7px; }
.vtg-depth-track {
  position: absolute; inset: 0; border-radius: 7px; overflow: hidden; pointer-events: none;
  /* A core sample: sky, grass, stone, deepslate, bedrock. */
  background: linear-gradient(180deg, #6f9bce 0%, #6e9150 12%, #6e6f74 48%, #3e424b 76%, #16181d 100%);
  border: 1px solid var(--vtg-line);
  box-shadow: inset 0 1px 3px rgba(0, 0, 0, 0.45);
}
/* The stratum the slice removed: struck through with hazard stripes. */
.vtg-depth-cut {
  position: absolute; inset: 0 0 auto 0;
  background: repeating-linear-gradient(-45deg, rgba(10, 13, 19, 0.75) 0 4px, rgba(24, 30, 42, 0.55) 4px 8px);
}
.vtg-depth-thumb {
  position: absolute; left: -3px; right: -3px; height: 0; pointer-events: none;
}
.vtg-depth-thumb::before {
  content: ''; position: absolute; left: 0; right: 0; top: -1.5px; height: 3px;
  background: var(--vtg-accent); border-radius: 2px;
  box-shadow: 0 0 6px rgba(91, 155, 255, 0.8), 0 1px 2px rgba(0, 0, 0, 0.6);
}
.vtg-depth-mark {
  position: absolute; left: 0; right: 0; height: 0; pointer-events: none;
}
.vtg-depth-mark i { position: absolute; left: -4px; width: 4px; top: -0.5px; height: 1px; background: rgba(230, 238, 251, 0.55); }
.vtg-depth-mark span {
  position: absolute; left: 17px; top: -5px; font: 9px var(--vtg-mono); color: var(--vtg-dim);
  text-shadow: 0 1px 2px rgba(0, 0, 0, 0.8);
}
.vtg-depth-close {
  width: 24px; height: 24px; flex: none; display: grid; place-items: center;
  border-radius: 7px; border: 1px solid transparent; background: transparent;
  color: var(--vtg-muted); cursor: pointer; padding: 0;
  transition: background 0.15s, color 0.15s, border-color 0.15s;
}
.vtg-depth-close:hover { background: rgba(132, 170, 230, 0.14); color: var(--vtg-text); border-color: var(--vtg-line); }
.vtg-depth-close svg { width: 13px; height: 13px; display: block; }
@keyframes vtg-rise-y { from { opacity: 0; transform: translate(-8px, -50%); } to { opacity: 1; transform: translate(0, -50%); } }

/* --- dimension picker ------------------------------------------------------ */
.vtg-dims {
  position: absolute; display: flex; align-items: center; gap: 3px; padding: 4px;
  /* Many dimensions (a data-pack world) scroll rather than push the row past
     the viewport edge; the bar keeps its own scrollbar out of the way. */
  max-width: calc(100% - 32px); overflow-x: auto; scrollbar-width: none;
  /* The centred variant carries its own translate, so it opts out of the
     shared rise animation's transform rather than fighting it. */
  animation: vtg-fade 0.4s cubic-bezier(0.4, 0, 0.2, 1) both;
}
.vtg-dims::-webkit-scrollbar { display: none; }
.vtg-dims-tc { top: 16px; left: 50%; transform: translateX(-50%); }
.vtg-dims-tl { top: 16px; left: 16px; }
.vtg-dims-tr { top: 16px; right: 16px; }
.vtg-dims-bl { bottom: 16px; left: 16px; }
.vtg-dims-br { bottom: 16px; right: 16px; }
@keyframes vtg-fade { from { opacity: 0; } to { opacity: 1; } }
.vtg-dim-btn {
  /* Each dimension carries a restrained accent of its own — the glyph wears it
     when idle, the whole pill when current. */
  --vtg-k: var(--vtg-accent);
  display: flex; align-items: center; gap: 7px; padding: 5px 11px; flex: none;
  border-radius: 9px; border: 1px solid transparent; background: transparent;
  font: 600 11px var(--vtg-sans); letter-spacing: 0.03em; color: var(--vtg-muted);
  cursor: pointer; white-space: nowrap;
  transition: background 0.15s, color 0.15s, border-color 0.15s;
}
.vtg-dim-btn.vtg-k-nether { --vtg-k: #ff8b4a; }
.vtg-dim-btn.vtg-k-end { --vtg-k: #b39bff; }
.vtg-dim-btn.vtg-k-custom { --vtg-k: #6fd6bd; }
.vtg-dim-btn:hover:not(:disabled) { background: rgba(132, 170, 230, 0.14); color: var(--vtg-text); border-color: var(--vtg-line); }
.vtg-dim-btn:active:not(:disabled) { background: rgba(91, 155, 255, 0.26); }
.vtg-dim-btn.vtg-on { background: var(--vtg-k); border-color: var(--vtg-k); color: #07101f; }
.vtg-dim-btn.vtg-on:hover { background: var(--vtg-k); color: #07101f; }
.vtg-dim-btn:disabled { opacity: 0.38; cursor: default; }
.vtg-dim-btn:focus-visible { outline: 2px solid var(--vtg-accent); outline-offset: 1px; }
.vtg-dim-btn.vtg-on:focus-visible { outline-color: var(--vtg-text); }
/* Fixed slot so swapping glyph → spinner never resizes the pill. */
.vtg-dim-ico { width: 15px; height: 15px; flex: none; display: grid; place-items: center; color: var(--vtg-k); }
.vtg-dim-ico svg { width: 15px; height: 15px; display: block; }
.vtg-dim-btn.vtg-on .vtg-dim-ico { color: inherit; }
.vtg-dim-spin {
  width: 11px; height: 11px; border-radius: 50%; border: 1.6px solid currentColor;
  border-top-color: transparent; animation: vtg-spin 0.7s linear infinite;
}
@keyframes vtg-spin { to { transform: rotate(360deg); } }
/* Tight viewports: only the current dimension keeps its name, the rest stay
   glyphs — the row still reads, and it stops crowding the corner panels. */
@media (max-width: 900px) {
  .vtg-dim-btn { padding: 6px 8px; }
  .vtg-dim-btn:not(.vtg-on) .vtg-dim-label { display: none; }
}
/* Phone width: both top corners are taken, so the row joins the bottom stack,
   sitting just above the navigation cluster. */
@media (max-width: 640px) {
  .vtg-dims-tc, .vtg-dims-tl, .vtg-dims-tr, .vtg-dims-bl, .vtg-dims-br {
    top: auto; bottom: 64px; left: 50%; right: auto; transform: translateX(-50%);
  }
}

/* --- small screens (phones, a single Surface Duo screen, split view) -------- */
/* The bottom corners can't sit beside the navigation cluster any more, so the
   lighting and quality panels move up into a row of their own, sharing the
   width. Panels never get wider than the screen, and an open panel leaves the
   map visible above the bottom stack. */
@media (max-width: 760px) {
  .vtg-panel { width: min(240px, calc(100% - 24px)); top: 12px; right: 12px; max-height: calc(100% - 196px); }
  .vtg-panel-tl { left: 12px; }
  .vtg-panel-bl, .vtg-panel-br { top: auto; bottom: 64px; width: calc(50% - 18px); max-height: calc(100% - 140px); }
  .vtg-panel-bl { left: 12px; }
  .vtg-panel-br { right: 12px; }
  .vtg-panel header { padding: 10px 11px; }
  .vtg-nav { bottom: 12px; gap: 3px; padding: 5px; max-width: calc(100% - 24px); }
  .vtg-depth { left: 12px; }
  .vtg-dims-tc, .vtg-dims-tl, .vtg-dims-tr, .vtg-dims-bl, .vtg-dims-br { bottom: 112px; }
}
/* Narrow phones: the coordinate readout is the first thing to go, so every
   button in the cluster still fits without scrolling. */
@media (max-width: 480px) {
  .vtg-coords, .vtg-coords + .vtg-nav-sep { display: none; }
  .vtg-nav { gap: 2px; }
  .vtg-navbtn { width: 32px; height: 32px; }
}

/* --- centre reticle (navigation reference) -------------------------------- */
.vtg-reticle {
  position: absolute; left: 50%; top: 50%; width: 30px; height: 30px;
  transform: translate(-50%, -50%); pointer-events: none; z-index: 4;
}
.vtg-ret-ring {
  position: absolute; inset: 0; border-radius: 50%;
  border: 1.5px solid rgba(180, 205, 240, 0.28); transform: scale(0.62);
  box-shadow: 0 0 0 1px rgba(0, 0, 0, 0.28);
  transition: border-color 0.2s ease, transform 0.2s ease;
}
.vtg-ret-dot {
  position: absolute; left: 50%; top: 50%; width: 4px; height: 4px; margin: -2px 0 0 -2px;
  border-radius: 50%; background: rgba(238, 244, 255, 0.85);
  box-shadow: 0 0 0 1px rgba(0, 0, 0, 0.5), 0 0 6px rgba(0, 0, 0, 0.55);
  transition: background 0.2s ease;
}
.vtg-reticle-on .vtg-ret-ring { border-color: rgba(143, 182, 232, 0.85); transform: scale(1); }
.vtg-reticle-on .vtg-ret-dot { background: #fff; }

@keyframes vtg-rise { from { opacity: 0; transform: translateY(8px); } to { opacity: 1; transform: none; } }
.vtg-nav { animation-name: vtg-rise-x; }
@keyframes vtg-rise-x { from { opacity: 0; transform: translate(-50%, 8px); } to { opacity: 1; transform: translate(-50%, 0); } }

/* --- keyboard focus -------------------------------------------------------- */
/* One ring for every control, drawn only for keyboard users. */
.vtg-navbtn:focus-visible,
.vtg-compass:focus-visible,
.vtg-depth-close:focus-visible,
.vtg-toggle:focus-visible,
.vtg-seg button:focus-visible {
  outline: 2px solid var(--vtg-accent); outline-offset: 1px;
}
.vtg-navbtn.vtg-on:focus-visible, .vtg-toggle.vtg-on:focus-visible { outline-color: var(--vtg-text); }

/* --- reduced motion -------------------------------------------------------- */
@media (prefers-reduced-motion: reduce) {
  .vtg-panel, .vtg-nav, .vtg-dims, .vtg-depth { animation: none; }
  .vtg-slider input[type=range]::-webkit-slider-thumb:hover { transform: none; }
  /* The spinner still has to read as "working", so it breathes instead of turns. */
  .vtg-dim-spin { animation: vtg-pulse 1.4s ease-in-out infinite; }
}
@keyframes vtg-pulse { 50% { opacity: 0.3; } }
`;

/** Inject the component stylesheet once. No-op on the server or after the first call. */
export function injectStyles(): void {
  if (typeof document === 'undefined') return;
  if (document.getElementById(STYLE_ID)) return;
  const style = document.createElement('style');
  style.id = STYLE_ID;
  style.textContent = CSS;
  document.head.appendChild(style);
}

/** Format an Rgb triple (0..1) as a CSS `rgb()` string. */
export function cssRgb(c: readonly [number, number, number]): string {
  return `rgb(${(c[0] * 255) | 0},${(c[1] * 255) | 0},${(c[2] * 255) | 0})`;
}
