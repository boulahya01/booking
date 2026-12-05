// Fictional database snapshot. Its clock is independent of Playwright's device clock.
export function snapshot(rows: any[], reason: string | null = null, ttl = 120_000) {
  const now = Date.now()
  const local = (instant: string, timezone: string) => new Intl.DateTimeFormat('sv-SE', {
    timeZone: timezone, year: 'numeric', month: '2-digit', day: '2-digit',
    hour: '2-digit', minute: '2-digit', second: '2-digit', hourCycle: 'h23'
  }).format(Date.parse(instant)).replace(' ', 'T')
  return {
    server_now: new Date(now).toISOString(), refresh_at: new Date(now + ttl).toISOString(),
    slots: rows.map(row => ({
      ...row, can_book: row.is_available === true && reason === null, block_reason: reason,
      local_starts_at: row.local_starts_at ?? local(row.starts_at, row.timezone),
      local_ends_at: row.local_ends_at ?? local(row.ends_at, row.timezone)
    }))
  }
}
