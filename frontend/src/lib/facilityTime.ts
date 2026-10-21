// Local wall times supplied by PostgreSQL already use the facility's timezone.
// Format them through UTC so stale timezone rules on a device cannot shift them.
export function facilityDisplayDate(value: string, timezone: string, localValue?: string) {
  if (localValue && /^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}$/.test(localValue)) {
    const date = new Date(`${localValue}Z`)
    if (Number.isFinite(date.getTime())) return { date, timeZone: 'UTC' }
  }
  return { date: new Date(value), timeZone: timezone || 'Africa/Casablanca' }
}

export function formatFacilityTime(value: string, timezone: string, locale: string, localValue?: string) {
  const { date, timeZone } = facilityDisplayDate(value, timezone, localValue)
  return new Intl.DateTimeFormat(locale, {
    timeZone, hour: '2-digit', minute: '2-digit', hourCycle: 'h23'
  }).format(date)
}
