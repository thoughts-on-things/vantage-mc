import { tileKey, type ManifestTile } from '../core/index.js';

export interface TileCandidate {
  ref: ManifestTile;
  distanceSq: number;
  priority: number;
}

/**
 * The shape of the streamed region: an ellipse in world XZ, aligned with the
 * view. Distances are measured along the screen's forward axis at full length
 * and along its lateral axis divided by `stretch`, so `stretch = 2` reaches
 * twice as far left and right as it does ahead. `stretch = 1` is the plain
 * disc around the focus.
 *
 * Why lateral only: three.js cameras hold the VERTICAL field of view fixed, so
 * a wider viewport sees the same distance ahead but proportionally more world
 * to each side. The viewport's aspect ratio is exactly how much wider.
 */
export interface ViewShape {
  /** Map yaw in radians (0 = looking toward −Z), the controls' `rotation`. */
  heading: number;
  /** Lateral reach multiplier, ≥ 1. */
  stretch: number;
}

export const DISC: ViewShape = { heading: 0, stretch: 1 };

/** A view shape as two projection rows: `(fx, fz)` is the unit forward axis
 *  and `(rx, rz)` the lateral axis pre-divided by the stretch, so the metric
 *  distance of offset (dx, dz) is `hypot(dx·fx + dz·fz, dx·rx + dz·rz)`.
 *  The fog shaders take the same four numbers as one vec4. */
export function viewAxes(shape: ViewShape): [fx: number, fz: number, rx: number, rz: number] {
  const s = Math.max(1, shape.stretch);
  const fx = Math.sin(shape.heading);
  const fz = -Math.cos(shape.heading);
  return [fx, fz, -fz / s, fx / s];
}

/** Squared metric distance of an XZ offset under {@link viewAxes}. */
export function metricSq(axes: readonly number[], dx: number, dz: number): number {
  const a = dx * axes[0]! + dz * axes[1]!;
  const b = dx * axes[2]! + dz * axes[3]!;
  return a * a + b * b;
}

/**
 * Query a regular sparse tile index by coordinate range. Work is proportional
 * to the visible grid, not the total manifest: a 100k-tile world and a 1k-tile
 * world cost the same to plan at the same view distance.
 *
 * `radius` and the returned `distanceSq` are in the {@link ViewShape} metric,
 * so a stretched shape returns the view-aligned ellipse, not a disc.
 */
export function nearbyTiles(
  index: ReadonlyMap<string, ManifestTile>,
  tileBlocks: number,
  focusX: number,
  focusZ: number,
  radius: number,
  predictedX = focusX,
  predictedZ = focusZ,
  shape: ViewShape = DISC,
): TileCandidate[] {
  const axes = viewAxes(shape);
  const radiusSq = radius * radius;
  // The ellipse's world-space bounding box: half-extent along X is
  // radius·hypot(fx, s·rx) (the forward and lateral semi-axes projected).
  const s = Math.max(1, shape.stretch);
  const halfX = radius * Math.hypot(axes[0], axes[2] * s * s);
  const halfZ = radius * Math.hypot(axes[1], axes[3] * s * s);
  const minX = Math.floor((focusX - halfX) / tileBlocks - 0.5);
  const maxX = Math.ceil((focusX + halfX) / tileBlocks - 0.5);
  const minZ = Math.floor((focusZ - halfZ) / tileBlocks - 0.5);
  const maxZ = Math.ceil((focusZ + halfZ) / tileBlocks - 0.5);
  const out: TileCandidate[] = [];
  for (let z = minZ; z <= maxZ; z++) {
    for (let x = minX; x <= maxX; x++) {
      const ref = index.get(tileKey(x, z));
      if (!ref) continue;
      const cx = (x + 0.5) * tileBlocks;
      const cz = (z + 0.5) * tileBlocks;
      const distanceSq = metricSq(axes, cx - focusX, cz - focusZ);
      if (distanceSq > radiusSq) continue;
      // Current distance keeps the centre sharp; a modest look-ahead component
      // lets fast pans spend their next request on where the camera is going.
      const priority = distanceSq * 0.72 + metricSq(axes, cx - predictedX, cz - predictedZ) * 0.28;
      out.push({ ref, distanceSq, priority });
    }
  }
  out.sort((a, b) => a.priority - b.priority || a.distanceSq - b.distanceSq);
  return out;
}

/** An admission plan: what streams in, and where the budgets cut it off. */
export interface AdmissionPlan {
  admitted: TileCandidate[];
  /** Distance² of the first candidate the budgets could NOT afford (tile
   *  count or bytes), or `null` when every candidate was admitted. This is
   *  the honest hires frontier — fog and the haze floor hug it so a budget
   *  cut reads as distance haze instead of a ragged cliff into the sky. */
  cutoffSq: number | null;
}

/** Nearest/highest-priority admission under both count and weighted budgets.
 *
 *  Admission is a contiguous nearest-first prefix: the first candidate that
 *  does not fit ends the plan. Skipping an expensive near tile while admitting
 *  cheap far ones would buy a few more resident tiles, but it shreds the view
 *  into an interleaved patchwork of crisp and remembered/absent tiles — the
 *  large-world artifact — and leaves no single frontier for fog to hide. */
export function admitTiles(
  candidates: readonly TileCandidate[],
  maxTiles: number,
  maxBytes: number,
  estimateBytes: (ref: ManifestTile) => number,
): AdmissionPlan {
  const admitted: TileCandidate[] = [];
  let bytes = 0;
  for (const candidate of candidates) {
    if (admitted.length >= maxTiles) return { admitted, cutoffSq: candidate.distanceSq };
    const weight = Math.max(1, estimateBytes(candidate.ref));
    // Always admit the nearest tile, even if one unusually large tile exceeds
    // the whole budget; a map that shows one tile is better than a retry loop.
    if (admitted.length > 0 && bytes + weight > maxBytes) {
      return { admitted, cutoffSq: candidate.distanceSq };
    }
    admitted.push(candidate);
    bytes += weight;
  }
  return { admitted, cutoffSq: null };
}
