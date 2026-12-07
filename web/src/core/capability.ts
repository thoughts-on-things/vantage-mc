// What the browser can do, asked before anything heavy loads. Lives in `core`
// (no three.js) so a page can decide whether to fetch the renderer at all.

/** Whether this browser can run the viewer: it needs a WebGL2 context. The
 *  probe context is released on the spot, because browsers cap live GL
 *  contexts (iOS at roughly eight) and one left for the collector would count
 *  against the viewer that follows it. `false` outside a browser. */
export function supportsWebGL2(): boolean {
  if (typeof document === 'undefined') return false;
  try {
    const gl = document.createElement('canvas').getContext('webgl2');
    gl?.getExtension('WEBGL_lose_context')?.loseContext();
    return gl !== null;
  } catch {
    return false;
  }
}
