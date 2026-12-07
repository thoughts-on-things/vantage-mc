import { describe, expect, it } from 'vitest';
import { supportsWebGL2 } from '../src/core/index.js';

describe('supportsWebGL2', () => {
  it('is false outside a browser instead of throwing', () => {
    expect(supportsWebGL2()).toBe(false);
  });
});
