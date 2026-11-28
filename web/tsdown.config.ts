import { defineConfig } from 'tsdown';

// Three entry points, each its own importable subpath:
//   @thoughts-on-things/vantage-mc/core  — isomorphic binary-format decoder
//   @thoughts-on-things/vantage-mc/three — three.js renderer + viewer engine
//   @thoughts-on-things/vantage-mc/react — React drop-in components
// three / react stay external (peer dependencies of the consumer).
export default defineConfig({
  entry: {
    'core/index': 'src/core/index.ts',
    'three/index': 'src/three/index.ts',
    'react/index': 'src/react/index.ts',
  },
  format: 'esm',
  target: 'es2022',
  platform: 'neutral',
  fixedExtension: false,
  dts: true,
  clean: true,
  treeshake: true,
  external: [/^three($|\/)/, /^react($|\/)/, /^react-dom($|\/)/],
});
