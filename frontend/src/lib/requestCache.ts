import { browser } from '$app/environment'

type CacheEntry<T> = {
  value: T
  expiresAt: number
}

const values = new Map<string, CacheEntry<unknown>>()
const inflight = new Map<string, Promise<unknown>>()
let generation = 0

// Only read a fresh value; private caches are cleared when auth identity changes.
export function peekCachedValue<T>(key: string): T | undefined {
  if (!browser) return undefined
  const entry = values.get(key)
  return entry && entry.expiresAt > performance.now() ? entry.value as T : undefined
}

export async function cachedRequest<T>(
  key: string,
  ttlMs: number,
  loader: () => Promise<T>,
  force = false
): Promise<T> {
  // Never share user-scoped data through the long-lived SSR module instance.
  // Browser caches are cleared again whenever the authenticated identity changes.
  if (!browser) return loader()

  const now = performance.now()
  const cached = values.get(key) as CacheEntry<T> | undefined

  if (!force && cached && cached.expiresAt > now) {
    return cached.value
  }

  if (!force) {
    const pending = inflight.get(key) as Promise<T> | undefined
    if (pending) return pending
  }

  const requestGeneration = generation
  const pending = loader().then((value) => {
    if (requestGeneration === generation && inflight.get(key) === pending) {
      values.set(key, { value, expiresAt: performance.now() + ttlMs })
    }
    return value
  }).finally(() => {
    if (inflight.get(key) === pending) inflight.delete(key)
  })

  inflight.set(key, pending)
  return pending
}

export function setCachedValue<T>(key: string, value: T, ttlMs: number): void {
  if (!browser) return
  values.set(key, { value, expiresAt: performance.now() + ttlMs })
}

export function invalidateRequestCache(prefix?: string): void {
  if (!browser) return
  generation += 1

  if (!prefix) {
    values.clear()
    inflight.clear()
    return
  }

  for (const key of values.keys()) {
    if (key.startsWith(prefix)) values.delete(key)
  }

  for (const key of inflight.keys()) {
    if (key.startsWith(prefix)) inflight.delete(key)
  }
}

export function clearRequestCache(): void {
  invalidateRequestCache()
}
