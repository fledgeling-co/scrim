import { defineConfig } from 'vitest/config';

// Unit tests for pure `lib/` logic (BP §15). Deliberately narrow.
//
// `include` names `lib/` only. The `e2e/` directory holds Playwright specs, which
// use the same `.spec.ts` suffix and would be collected by a default glob — vitest
// would then load `@playwright/test` outside a Playwright runner and fail in a way
// that looks like a product defect. Two runners, two directories, no overlap.
//
// `lib/site.ts` starts with `import 'server-only'`, which throws by design when it
// is reached outside a React Server Component. That guard is correct in the app and
// meaningless in a unit test, so it resolves to an empty module here. Aliasing it is
// the documented approach; the alternative is not testing the module at all.
export default defineConfig({
  resolve: {
    alias: {
      'server-only': new URL('./test/stubs/server-only.ts', import.meta.url).pathname,
    },
  },
  test: {
    environment: 'node',
    include: ['lib/**/*.test.ts'],
  },
});
