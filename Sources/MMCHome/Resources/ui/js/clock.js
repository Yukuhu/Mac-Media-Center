/** The clock's text for `date` in `language`, with the Mac's 24-hour setting (`'24h'` or `'12h'`). */
export function clockText(date, language, clock) {
  const twelve = clock === '12h';
  return new Intl.DateTimeFormat(language, {
    hour: twelve ? 'numeric' : '2-digit',
    minute: '2-digit',
    hourCycle: twelve ? 'h12' : 'h23',
  }).format(date);
}

/** Milliseconds from `date` to the start of the next minute (every time zone in use is a whole number of minutes). */
export function msToNextMinute(date) {
  const ms = date.getTime();
  return 60_000 - (((ms % 60_000) + 60_000) % 60_000);
}
