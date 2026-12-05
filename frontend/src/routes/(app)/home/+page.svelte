<script lang="ts">
  import { onMount } from 'svelte'
  import HomeMatches from '$lib/components/HomeMatches.svelte'
  import PitchCard from '$lib/components/PitchCard.svelte'
  import SegmentedControl from '$lib/components/SegmentedControl.svelte'
  import Button from '$lib/components/Button.svelte'
  import LoadingShape from '$lib/components/LoadingShape.svelte'
  import Icon from '$lib/components/Icon.svelte'
  import { _, locale } from 'svelte-i18n'
  import { authState } from '$lib/stores/auth'
  import { logger } from '$lib/logger'
  import { listActiveFacilities, type FacilitySummary } from '$lib/facilityApi'
  import { peekCachedValue } from '$lib/requestCache'

  const cachedPitches = peekCachedValue<FacilitySummary[]>('facilities:active')
  let pitches: FacilitySummary[] = cachedPitches ?? []
  let pitchesLoading = cachedPitches === undefined
  let pitchesError = false
  let pitchesLoaded = cachedPitches !== undefined
  let refreshing = false
  let selectedSport = 'all'
  let disposed = false
  $: sports = Array.from(new Set(pitches.map((pitch) => String(pitch.sport_type || '').trim().toLowerCase()).filter(Boolean))).sort()
  $: filteredPitches = selectedSport === 'all' ? pitches : pitches.filter((pitch) => String(pitch.sport_type || '').trim().toLowerCase() === selectedSport)
  $: firstName = $authState.user?.full_name?.trim().split(/\s+/)[0] || ''
  $: isArabic = ($locale || 'en').startsWith('ar')
  $: sportOptions = [{ value: 'all', label: isArabic ? 'الكل' : 'All' }, ...sports.map((sport) => ({ value: sport, label: sportLabel(sport, isArabic) }))]

  function sportLabel(value: string, ar: boolean) {
    if (!ar) return value.charAt(0).toUpperCase() + value.slice(1)
    return ({ football: 'كرة القدم', basketball: 'كرة السلة', volleyball: 'الكرة الطائرة', tennis: 'التنس' } as Record<string, string>)[value] || value
  }

  async function fetchPitches(force = false) {
    if (refreshing) return
    refreshing = true
    pitchesLoading = !pitchesLoaded
    pitchesError = false
    try {
      const next = await listActiveFacilities(force)
      if (!disposed) { pitches = next; pitchesLoaded = true }
    } catch (error) {
      logger.error('[Home Page] Failed to load pitches:', error)
      if (!disposed) pitchesError = true
    } finally {
      if (!disposed) { pitchesLoading = false; refreshing = false }
    }
  }

  onMount(() => { if (!pitchesLoaded) void fetchPitches(); return () => { disposed = true } })
</script>

<svelte:head><title>{isArabic ? 'العب' : 'Play'} · UNEEM</title></svelte:head>

<main class="uneem-page home-page">
  <header class="home-header">
    <div class="min-w-0">
      {#if firstName}<p class="home-greeting">{isArabic ? `مرحباً ${firstName}` : `Hi ${firstName}`}</p>{/if}
      <h1 class="uneem-title">{isArabic ? 'العب اليوم' : 'Play today'}</h1>
    </div>
  </header>

  <HomeMatches />
  <section id="facilities" aria-labelledby="facilities-heading">
    <div class="facilities-heading">
      <h2 id="facilities-heading">{isArabic ? 'المرافق' : 'Facilities'}</h2>
      <button type="button" class="uneem-icon-button" disabled={refreshing} aria-busy={refreshing} aria-label={isArabic ? 'تحديث المرافق' : 'Refresh facilities'} on:click={() => void fetchPitches(true)}>
        <Icon name="refresh-cw" size={18} className={refreshing ? 'animate-spin' : ''} />
      </button>
    </div>
    {#if sports.length > 1}
      <div class="sport-filter">
        <SegmentedControl options={sportOptions} value={selectedSport} ariaLabel={isArabic ? 'تصفية حسب الرياضة' : 'Filter by sport'} scrollable onChange={(value) => (selectedSport = value)} />
      </div>
    {/if}
    {#if pitchesError}
      <div class="facilities-error" role="alert">
        <p>{isArabic ? 'تعذر تحميل المرافق' : 'Couldn’t load facilities'}</p>
        <Button variant="secondary" size="sm" on:click={() => void fetchPitches(true)}>{$_('common.retry')}</Button>
      </div>
    {/if}
    {#if pitchesLoading}
      <div class="facilities-grid" aria-busy="true" aria-label={$_('common.loading')}>
        {#each [1, 2] as _}
          <div class="facility-skeleton" aria-hidden="true">
            <div class="flex items-center gap-4"><LoadingShape className="h-12 w-12 rounded-xl" /><div class="flex-1 space-y-3"><LoadingShape className="h-4 w-3/4" /><LoadingShape className="h-3 w-1/2" /></div></div>
            <div class="flex items-center justify-between gap-4"><LoadingShape className="h-3 w-24" /><LoadingShape className="h-3 w-20" /></div>
          </div>
        {/each}
      </div>
    {:else if pitches.length === 0 && !pitchesError}
      <div class="facilities-empty"><Icon name="map-pin" size={28} /><p>{isArabic ? 'لا توجد مرافق حالياً' : 'No facilities yet'}</p></div>
    {:else if pitches.length > 0 && filteredPitches.length === 0}
      <div class="facilities-empty">
        <Icon name="search" size={28} /><p>{isArabic ? 'لا توجد مرافق لهذه الرياضة' : 'No facility for this sport'}</p>
        <Button variant="secondary" on:click={() => (selectedSport = 'all')}>{isArabic ? 'عرض الكل' : 'Show all'}</Button>
      </div>
    {:else if filteredPitches.length > 0}
      <div class="facilities-grid" aria-busy={refreshing}>
        {#each filteredPitches as pitch (pitch.id)}<PitchCard {pitch} />{/each}
      </div>
    {/if}
  </section>
</main>

<style>
  .home-page { max-width: 64rem; }
  .home-header { margin-bottom: 24px; }
  .home-greeting { margin-bottom: 6px; color: var(--text-secondary); font-size: 14px; font-weight: 400; }
  .facilities-heading { display: flex; align-items: center; justify-content: space-between; gap: 16px; margin-bottom: 12px; }
  .facilities-heading h2 { font-size: 22px; font-weight: 500; letter-spacing: var(--tracking-tight); }
  .sport-filter { margin-bottom: 20px; }
  .facilities-grid { display: grid; grid-template-columns: minmax(0, 1fr); gap: 16px; }
  .facility-skeleton { display: flex; min-height: 156px; flex-direction: column; justify-content: space-between; gap: 20px; padding: 18px; border-radius: var(--radius-lg); background: var(--surface); }
  .facilities-error { display: flex; flex-wrap: wrap; align-items: center; justify-content: space-between; gap: 12px; margin-bottom: 20px; padding: 16px; border-radius: var(--radius-lg); background: var(--danger-light); }
  .facilities-error p { flex: 1 1 180px; color: var(--danger); font-size: 14px; }
  .facilities-empty { display: flex; align-items: center; flex-direction: column; gap: 16px; padding: 48px 16px; color: var(--text-secondary); text-align: center; }
  .facilities-empty p { color: var(--text); font-size: 16px; font-weight: 500; }
  @media (min-width: 640px) { .facilities-grid { grid-template-columns: repeat(2, minmax(0, 1fr)); gap: 20px; } }
</style>
