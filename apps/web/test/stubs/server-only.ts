// `server-only` throws when imported outside a React Server Component. That guard is
// what keeps `lib/site.ts` off the client, and it is exactly right in the app. Under
// vitest there is no server context, so the import would throw before any assertion
// ran. This empty module stands in for it — aliased in `vitest.config.ts`, and
// nowhere else, so the real guard still holds everywhere it matters.
export {};
