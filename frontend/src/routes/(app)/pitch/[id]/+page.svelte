<script lang="ts">
  import { authState, hasFullAccess } from '$lib/stores/auth'
  import { onMount } from 'svelte'
  import { browser } from '$app/environment'
  import { goto } from '$app/navigation'
  import { page } from '$app/stores'
  import { getFacility, type FacilityDetails } from '$lib/facilityApi'
  import { peekCachedValue } from '$lib/requestCache'
  import { listMyMatches, type MyMatch } from '$lib/matchApi'
  import Modal from '$lib/components/Modal.svelte'
  import { createOpenMatch, MatchApiError, matchErrorCopy } from '$lib/matchApi'
  let invitation: CreatedBooking | null = null
  let sheet = false
  let needed = 1
  let publishing = false
  let publishError = ''
  async function publish() {
    if (!invitation || !pitch || publishing) return
    publishing = true
    publishError = ''
    try {
      await createOpenMatch(invitation.id, pitch.capacity - 1 - needed)
      sheet = false
      invitation = null
      await goto('/bookings')
    } catch (e) {
      publishError = matchErrorCopy(e instanceof MatchApiError ? e.code : 'unknown', $locale)
    } finally { publishing = false }
  }
  import SlotCard from '$lib/components/SlotCard.svelte'
  import BookingModal from '$lib/components/BookingModal.svelte'
  import Icon from '$lib/components/Icon.svelte'
  import Button from '$lib/components/Button.svelte'
  import { _, locale } from 'svelte-i18n'
  import {
    getPitchAvailability,
    BookingApiError,
    type AvailabilitySlot, type CreatedBooking
  } from '$lib/bookingApi'
  import { bookingFailureMessage } from '$lib/ux/bookingFailure'

  let pitch: FacilityDetails | null = null
  let slots: AvailabilitySlot[] = []
  let myMatches: MyMatch[] = []
  let loadedKey = ''
  let availabilityVersion = 0
  let loading = true
  let loadingSlots = true
  let error: string | null = null
  let errorSlots: string | null = null
  let selectedSlot: (AvailabilitySlot & { pitch_name?: string }) | null = null
  let fetchVersion = 0
  let refreshTimer: ReturnType<typeof setTimeout>
  let expiresAt = 0

  $: pitchId = $page.params.id
  $: ar = ($locale || 'en').startsWith('ar')
  $: pageKey = pitchId + ':' + ($authState.user?.id ?? '')
  $: policySummary = slots.find(s => s.is_available && ['active_booking_exists', 'booking_frequency_limited'].includes(s.block_reason ?? ''))
  $: grouped = slots.reduce<Record<string, AvailabilitySlot[]>>((groups, slot) => {
    const day = slot.datetime_start_local?.slice(0, 10)
    if (day) (groups[day] ??= []).push(slot)
    return groups
  }, {})

  function invalidateSlots() {
    availabilityVersion++
    clearTimeout(refreshTimer)
    expiresAt = 0
    slots = []
    if (selectedSlot) selectedSlot = { ...selectedSlot, can_book: false }
  }

  async function fetchPitch(force = false) {
    const version = fetchVersion
    if (!pitchId) { loading = false; return }
    try {
      const data = await getFacility(pitchId, force)
      if (version !== fetchVersion) return
      pitch = data
      error = null
    } catch {
      if (version !== fetchVersion) return
      error = $_('common.error')
    } finally {
      if (version === fetchVersion) loading = false
    }
  }

  async function fetchSlots() {
    if (!pitchId) return
    clearTimeout(refreshTimer)
    const request = ++availabilityVersion
    const started = performance.now()
    expiresAt = 0
    slots = slots.map(slot => ({ ...slot, can_book: false }))
    if (selectedSlot) selectedSlot = { ...selectedSlot, can_book: false }
    loadingSlots = true
    errorSlots = null
    try {
      if (!navigator.onLine) throw new BookingApiError('network')
      const result = await getPitchAvailability(pitchId)
      if (request !== availabilityVersion) return
      expiresAt = started + result.refreshAfter
      const remaining = expiresAt - performance.now()
      if (remaining <= 0) {
        invalidateSlots()
        refreshTimer = setTimeout(fetchSlots, 50)
        return
      }
      slots = result.slots
      if (selectedSlot) {
        const fresh = slots.find(slot => slot.datetime_start === selectedSlot?.datetime_start)
        selectedSlot = { ...selectedSlot, can_book: fresh?.can_book === true }
      }
      refreshTimer = setTimeout(() => { invalidateSlots(); void fetchSlots() }, remaining)
    } catch (fetchError) {
      if (request !== availabilityVersion) return
      slots = []
      errorSlots = bookingFailureMessage(fetchError instanceof BookingApiError ? fetchError.code : 'unknown', $locale)
      if (navigator.onLine && !document.hidden) refreshTimer = setTimeout(fetchSlots, 10_000)
    } finally {
      if (request === availabilityVersion) loadingSlots = false
    }
  }

  async function fetchMembership() {
    const version = fetchVersion
    try {
      const matches = await listMyMatches(true)
      if (version === fetchVersion) myMatches = matches
    } catch { /* Membership labels are optional. Eligibility comes from PostgreSQL. */ }
  }

  $: if (pitchId && browser && pageKey !== loadedKey) {
    sheet = false
    invitation = null
    loadedKey = pageKey
    fetchVersion++
    invalidateSlots()
    selectedSlot = null
    myMatches = []
    error = null
    pitch = peekCachedValue<FacilityDetails>('facility:' + pitchId) ?? null
    loading = !pitch
    if ($authState.user) {
      void fetchPitch()
      void fetchSlots()
      void fetchMembership()
    }
  }

  onMount(() => {
    function resume() {
      invalidateSlots()
      if (!document.hidden && pitchId) { void fetchSlots(); void fetchMembership() }
    }
    function restore(event: PageTransitionEvent) { if (event.persisted) resume() }
    document.addEventListener('visibilitychange', resume)
    window.addEventListener('online', resume)
    window.addEventListener('offline', resume)
    window.addEventListener('pageshow', restore)
    return () => {
      fetchVersion++
      invalidateSlots()
      document.removeEventListener('visibilitychange', resume)
      window.removeEventListener('online', resume)
      window.removeEventListener('offline', resume)
      window.removeEventListener('pageshow', restore)
    }
  })

  function openBooking(slot: AvailabilitySlot) {
    if (!$hasFullAccess) { void goto('/verification'); return }
    if (!navigator.onLine || !expiresAt || performance.now() >= expiresAt) { void fetchSlots(); return }
    if (slot.can_book && slots.includes(slot)) selectedSlot = { ...slot, pitch_name: pitch?.name }
  }

  function viewBooking(slot: AvailabilitySlot) {
    if (slot.booking_id) void goto('/bookings/' + slot.booking_id)
  }

  function onBookingCompleted(booking: CreatedBooking) {
    invitation = booking
    needed = 1
    publishError = ''
    slots = slots.map(slot => Date.parse(slot.datetime_start) === Date.parse(booking.starts_at)
      ? { ...slot, can_book: false, booking_id: booking.id, booked_by_me: true, is_available: false }
      : { ...slot, can_book: false })
    void fetchSlots()
  }

  function groupLabel(dateKey: string) {
    return new Intl.DateTimeFormat($locale || 'en', {
      timeZone: 'UTC', weekday: 'long', month: 'short', day: 'numeric'
    }).format(Date.parse(dateKey + 'T12:00:00Z'))
  }

  function hoursLabel() {
    const open = pitch?.open_time?.slice(0, 5) || ''
    const close = pitch?.close_time?.slice(0, 5) || ''
    if (!open || !close) return ''
    return close < open
      ? `${open}–${close} ${ar ? '(اليوم التالي)' : '(next day)'}`
      : `${open}–${close}`
  }
</script>

<svelte:head>
  <title>{pitch?.name || (ar ? 'المرفق' : 'Facility')} · UNEEM</title>
</svelte:head>

<main class="uneem-page-narrow pitch-page">
  {#if loading}
    <div class="space-y-4" aria-busy="true">
      <div class="h-10 w-24 animate-pulse rounded-xl bg-surface-level-1"></div>
      <div class="h-32 animate-pulse rounded-[22px] bg-surface-level-1"></div>
      <div class="slot-grid">
        {#each [1,2,3,4] as _}
          <div class="h-[144px] animate-pulse rounded-[18px] bg-surface-level-1"></div>
        {/each}
      </div>
    </div>
  {:else if error || !pitch}
    <section class="uneem-empty">
      <p class="font-medium text-text">
        {error || (ar ? 'المرفق غير موجود' : 'Facility not found')}
      </p>
      <Button on:click={() => fetchPitch(true)} variant="secondary" className="mt-4">
        {$_('common.retry')}
      </Button>
    </section>
  {:else}
    <a href="/home" class="uneem-text-action mb-4">
      <Icon name={ar ? 'arrow-right' : 'arrow-left'} size={17}/>
      {ar ? 'رجوع' : 'Back'}
    </a>

    <header class="pitch-heading">
      <h1>{pitch.name}</h1>
      <p class="pitch-location"><Icon name="map-pin" size={17}/><span>{pitch.location || $_('bookings.unknown_location')}</span></p>
      <div class="pitch-facts">
        {#if hoursLabel()}<span><Icon name="clock" size={16}/><bdi>{hoursLabel()}</bdi></span>{/if}
        {#if pitch.capacity > 1}<span><Icon name="users" size={16}/>{pitch.capacity} {ar ? 'لاعبين' : 'players'}</span>{/if}
      </div>
    </header>

    {#if invitation && pitch.capacity > 1}
      <Button variant="secondary" on:click={() => sheet = true}>{ar ? 'تحتاج إلى لاعبين؟' : 'Need more players?'}</Button>
      <Modal bind:open={sheet} closeDisabled={publishing} title={ar ? 'عدد اللاعبين المطلوبين' : 'Players needed'}>
        <div class="flex items-center justify-center gap-6">
          <button class="uneem-icon-button" disabled={publishing || needed <= 1} aria-label={ar ? 'تقليل العدد' : 'Fewer players'} on:click={() => needed--}>−</button>
          <output aria-live="polite">{needed}</output>
          <button class="uneem-icon-button" disabled={publishing || needed >= pitch.capacity - 1} aria-label={ar ? 'زيادة العدد' : 'More players'} on:click={() => needed++}>+</button>
        </div>
        {#if publishError}<p role="alert">{publishError}</p>{/if}
        <svelte:fragment slot="footer"><Button fullWidth loading={publishing} on:click={publish}>{ar ? 'نشر المباراة' : 'Publish match'}</Button></svelte:fragment>
      </Modal>
    {/if}
    <section>
      <div class="times-heading">
        <div><h2>{ar ? 'اختر وقتك' : 'Choose your time'}</h2><p>{ar ? 'خلال 22 ساعة القادمة' : 'Next 22 hours'}</p></div>
        {#if loadingSlots && slots.length > 0}
          <span class="text-xs font-medium text-text-muted">
            {ar ? 'تحديث…' : 'Refreshing…'}
          </span>
        {/if}
      </div>

      {#if loadingSlots && slots.length === 0}
        <div class="slot-grid" aria-busy="true">
          {#each [1,2,3,4] as _}
            <div class="h-[144px] animate-pulse rounded-[18px] bg-surface-level-1"></div>
          {/each}
        </div>
      {:else if errorSlots && slots.length === 0}
        <div class="flex flex-col gap-4 rounded-[22px] bg-surface p-5" role="alert">
          <p class="text-sm font-medium text-danger">{errorSlots}</p>
          <Button on:click={() => fetchSlots()} variant="secondary" fullWidth>
            {$_('common.retry')}
          </Button>
        </div>
      {:else if slots.length === 0}
        <div class="uneem-empty py-8">
          <p class="font-medium text-text-muted">{$_('pitch.no_slots')}</p>
        </div>
      {:else}
        {#if errorSlots}
          <div class="mb-3 flex items-center justify-between gap-3 rounded-[14px] bg-danger-light px-3.5 py-3 text-sm font-medium text-danger">
            <span>{errorSlots}</span>
            <Button on:click={() => fetchSlots()} variant="ghost" size="sm">{$_('common.retry')}</Button>
          </div>
        {/if}

        {#if policySummary}
          <div id="booking-policy" class="booking-policy" role="status">
            <Icon name="calendar-days" size={17}/>
            <div class="booking-policy-content">
              <p class="policy-reason">{policySummary.block_reason === 'booking_frequency_limited'
                ? (ar ? `يسمح هذا المرفق بحجز واحد كل ${pitch.booking_frequency_days} أيام.` : `This facility allows one booking every ${pitch.booking_frequency_days === 1 ? 'day' : `${pitch.booking_frequency_days} days`}.`)
                : (ar ? 'لديك حجز قادم أو جارٍ بالفعل.' : 'You already have an upcoming or current booking.')}</p>
              <a href="/matches" class="policy-match-link">{ar ? 'يمكنك الانضمام إلى مباراة مفتوحة' : 'You can still join an open match'}<Icon name={ar ? 'arrow-left' : 'arrow-right'} size={15}/></a>
            </div>
          </div>
        {/if}
        <div class="space-y-7">
          {#each Object.entries(grouped) as [day, daySlots]}
            <div>
              <h3 class="mb-3 text-sm font-medium text-text-secondary">
                {groupLabel(day)}
              </h3>
              <div class="slot-grid">
                {#each daySlots as slot (`${slot.pitch_id}:${Date.parse(slot.datetime_start)}`)}
                  <SlotCard
                    slotData={{ ...slot, joined_by_me: myMatches.some(m => m.booking_id === slot.booking_id && m.member_role !== 'organizer') }}
                    onBook={() => openBooking(slot)}
                    onView={() => viewBooking(slot)}
                  />
                {/each}
              </div>
            </div>
          {/each}
        </div>

      {/if}
    </section>
  {/if}
</main>

{#if selectedSlot}
  <BookingModal
    slotData={selectedSlot}
    eligibilityIsCurrent={() => navigator.onLine && !document.hidden && performance.now() < expiresAt}
    onClose={() => selectedSlot = null}
    onBooked={onBookingCompleted}
    onUnavailable={fetchSlots}
  />
{/if}

<style>
  .pitch-heading { padding: 4px 0 28px; }
  .pitch-heading h1 { font-size: clamp(28px, 5vw, 36px); font-weight: 500; letter-spacing: var(--tracking-tight); line-height: 1.2; overflow-wrap: anywhere; }
  .pitch-location { display: flex; align-items: flex-start; gap: 8px; margin-top: 12px; color: var(--text-secondary); font-size: 14px; line-height: 1.5; overflow-wrap: anywhere; }
  .pitch-location :global(svg) { margin-top: 2px; flex-shrink: 0; }
  .pitch-facts { display: flex; flex-wrap: wrap; gap: 8px; margin-top: 18px; }
  .pitch-facts > span { display: inline-flex; align-items: center; gap: 8px; padding: 9px 12px; border-radius: 12px; background: var(--surface); color: var(--text-secondary); font-size: 13px; }
  .times-heading { display: flex; justify-content: space-between; align-items: center; gap: 16px; margin-bottom: 24px; }
  .times-heading h2 { font-size: 21px; font-weight: 500; letter-spacing: var(--tracking-tight); }
  .times-heading p { margin-top: 5px; color: var(--text-muted); font-size: 13px; }
  .slot-grid { display: grid; grid-template-columns: minmax(0, 1fr); gap: 12px; }
  .booking-policy { display: flex; align-items: flex-start; gap: 10px; padding: 14px 16px; margin-bottom: 20px; border-radius: 14px; background: var(--surface-level-1); color: var(--text-secondary); font-size: 13px; line-height: 1.6; }
  .booking-policy :global(svg) { flex-shrink: 0; margin-top: 2px; }
  .booking-policy-content { min-width: 0; }
  .policy-reason { color: var(--text); font-weight: 500; }
  .policy-match-link { display: inline-flex; align-items: center; gap: 8px; min-height: 44px; margin-top: 4px; font-weight: 500; color: var(--primary); }
  .policy-match-link:hover { text-decoration: underline; }
  .policy-match-link:focus-visible { outline: 2px solid var(--primary); outline-offset: 3px; border-radius: 4px; }
  @media (min-width: 640px) { .slot-grid { grid-template-columns: repeat(2, minmax(0, 1fr)); gap: 16px; } }
</style>
