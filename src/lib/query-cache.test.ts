import { describe, expect, it } from 'vitest'
import { QueryClient } from '@tanstack/react-query'
import {
  CACHE_TIERS,
  CUSTOMER_STALE_TIME,
  REFERENCE_GC_TIME,
  REFERENCE_STALE_TIME,
  applyCacheTiers,
} from './query-cache'

function client() {
  const qc = new QueryClient({ defaultOptions: { queries: { staleTime: 30_000 } } })
  applyCacheTiers(qc)
  return qc
}

describe('applyCacheTiers', () => {
  it('registers every tier', () => {
    const qc = client()
    for (const tier of CACHE_TIERS) {
      expect(qc.getQueryDefaults(tier.queryKey)).toMatchObject({
        staleTime: tier.staleTime,
        gcTime: tier.gcTime,
      })
    }
  })

  it('applies a tier to every key under its prefix', () => {
    const qc = client()
    expect(qc.getQueryDefaults(['locations', 'active']).staleTime).toBe(REFERENCE_STALE_TIME)
    expect(qc.getQueryDefaults(['staff', 'names', ['a', 'b']]).staleTime).toBe(REFERENCE_STALE_TIME)
    expect(qc.getQueryDefaults(['receivers', 'active'])).toMatchObject({
      staleTime: CUSTOMER_STALE_TIME,
      gcTime: REFERENCE_GC_TIME,
    })
  })

  it('leaves live operational keys on the app default', () => {
    const qc = client()
    for (const key of [['orders', {}], ['inventory'], ['drivers'], ['notifications'], ['dashboard', 'operations']]) {
      expect(qc.getQueryDefaults(key).staleTime).toBeUndefined()
      expect(qc.defaultQueryOptions({ queryKey: key }).staleTime).toBe(30_000)
    }
  })

  it('lets an explicit per-query staleTime win over the tier', () => {
    const qc = client()
    const opts = qc.defaultQueryOptions({ queryKey: ['permissions', 'catalog'], staleTime: Infinity })
    expect(opts.staleTime).toBe(Infinity)
    expect(qc.defaultQueryOptions({ queryKey: ['permissions', 'roles'] }).staleTime).toBe(REFERENCE_STALE_TIME)
  })

  it('accepts a custom tier list', () => {
    const qc = new QueryClient()
    applyCacheTiers(qc, [{ queryKey: ['x'], staleTime: 1, gcTime: 2 }])
    expect(qc.getQueryDefaults(['x', 'y'])).toMatchObject({ staleTime: 1, gcTime: 2 })
    expect(qc.getQueryDefaults(['companies']).staleTime).toBeUndefined()
  })
})
