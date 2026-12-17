import type { QueryClient, QueryKey } from '@tanstack/react-query'

/**
 * Cache tiers for data that rarely changes.
 *
 * The app-wide default (`staleTime: 30s`, set in `main.tsx`) suits live
 * operational data: orders, inventory quantities, drivers, notifications. Reference
 * data such as companies, locations, staff, templates and permission policy changes
 * a few times a week, almost always through this app's own admin screens. Those
 * screens already `invalidateQueries` their key on every successful mutation,
 * so a long `staleTime` only skips the redundant refetch each time a page or
 * picker dialog mounts. An in-app edit still shows up straight away.
 *
 * What a tier does NOT cover is a change made somewhere else (another user,
 * another tab, or a server-side trigger). `staleTime` is the most that can lag
 * behind, so it is sized per key to how such changes happen.
 *
 * Tiers are registered by query-key PREFIX via `setQueryDefaults`, so every
 * `useQuery` whose key starts with the prefix picks them up: `['locations']`
 * also covers `['locations', 'active']`. A per-query `staleTime` still wins.
 */

const MINUTE = 60_000

/** Changes only via admin screens (which invalidate on save). */
export const REFERENCE_STALE_TIME = 10 * MINUTE

/**
 * Customers can also be created server-side: `trg_set_package_receiver`
 * auto-creates a receiver for a hand-typed email on package insert. That
 * path is covered by invalidating after createPackage, but keep the window
 * short for packages created elsewhere.
 */
export const CUSTOMER_STALE_TIME = 5 * MINUTE

/** Keep unused reference lists in memory across page navigations. */
export const REFERENCE_GC_TIME = 30 * MINUTE

export interface CacheTier {
  readonly queryKey: QueryKey
  readonly staleTime: number
  readonly gcTime: number
}

export const CACHE_TIERS: readonly CacheTier[] = [
  // Directory / reference lists
  { queryKey: ['companies'], staleTime: REFERENCE_STALE_TIME, gcTime: REFERENCE_GC_TIME },
  { queryKey: ['locations'], staleTime: REFERENCE_STALE_TIME, gcTime: REFERENCE_GC_TIME },
  { queryKey: ['staff'], staleTime: REFERENCE_STALE_TIME, gcTime: REFERENCE_GC_TIME },
  { queryKey: ['email-templates'], staleTime: REFERENCE_STALE_TIME, gcTime: REFERENCE_GC_TIME },
  { queryKey: ['receivers'], staleTime: CUSTOMER_STALE_TIME, gcTime: REFERENCE_GC_TIME },
  // Access policy (the catalog sets its own `staleTime: Infinity`). The UI only
  // uses these for display; RLS enforces access whatever the cache says.
  { queryKey: ['permissions'], staleTime: REFERENCE_STALE_TIME, gcTime: REFERENCE_GC_TIME },
  // Settings
  { queryKey: ['notification-thresholds'], staleTime: REFERENCE_STALE_TIME, gcTime: REFERENCE_GC_TIME },
  { queryKey: ['notification-mutes'], staleTime: REFERENCE_STALE_TIME, gcTime: REFERENCE_GC_TIME },
]

/** Register every cache tier on the client. Call once, before rendering. */
export function applyCacheTiers(client: QueryClient, tiers: readonly CacheTier[] = CACHE_TIERS): void {
  for (const { queryKey, staleTime, gcTime } of tiers) {
    client.setQueryDefaults(queryKey, { staleTime, gcTime })
  }
}
