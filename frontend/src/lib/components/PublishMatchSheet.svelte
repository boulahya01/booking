<script lang="ts">
  import Modal from './Modal.svelte'
  import Button from './Button.svelte'
  import { locale } from 'svelte-i18n'
  import { createOpenMatch, MatchApiError, matchErrorCopy } from '$lib/matchApi'
  import { listBookingRoster } from '$lib/bookingApi'
  import { onMount } from 'svelte'
  export let bookingId: string
  export let capacity: number
  export let onClose: () => void
  export let onPublished: () => void
  let open = true
  let needed = 1
  let maximum = 0
  let busy = false
  let error = ''
  $: ar = ($locale || 'en').startsWith('ar')
  onMount(async () => {
    try { const rows = await listBookingRoster(bookingId, true)
      maximum = capacity - 1 - rows.filter(r => r.member_role !== 'organizer' && r.source !== 'joined' && r.reservation_id).length
    } catch { error = ar ? 'تعذر تحميل قائمة اللاعبين.' : 'Couldn’t load the player list.' }
  })
  async function publish() {
    if (busy || needed > maximum) return
    busy = true
    try { await createOpenMatch(bookingId, maximum - needed); onPublished() }
    catch (e) { error = matchErrorCopy(e instanceof MatchApiError ? e.code : 'unknown', $locale) }
    finally { busy = false }
  }
</script>
<Modal bind:open closeDisabled={busy} title={ar ? 'عدد اللاعبين المطلوبين' : 'Players needed'} on:close={onClose}>
  <div class="flex items-center justify-center gap-6">
    <button class="uneem-icon-button" disabled={busy || needed <= 1} aria-label={ar ? 'تقليل العدد' : 'Fewer players'} on:click={() => needed--}>−</button>
    <output aria-live="polite">{needed}</output>
    <button class="uneem-icon-button" disabled={busy || needed >= maximum} aria-label={ar ? 'زيادة العدد' : 'More players'} on:click={() => needed++}>+</button>
  </div>
  {#if error}<p role="alert">{error}</p>{/if}
  <svelte:fragment slot="footer"><Button fullWidth disabled={maximum < needed} loading={busy} on:click={publish}>{ar ? 'نشر المباراة' : 'Publish match'}</Button></svelte:fragment>
</Modal>
