// Small display helpers shared by every page.

export const num = (v: number | null | undefined) => (v ?? 0).toLocaleString('en-IN')

export const pct = (v: number | null | undefined) => (v == null ? '–' : `${Math.round(v)}%`)

/** "2026-12-08T21:18:00.123" -> "2026-12-08" */
export const day = (iso?: string | null) => (iso ? iso.slice(0, 10) : '–')

/** "2026-12-08T21:18:00.123" -> "2026-12-08 21:18" */
export const when = (iso?: string | null) => (iso ? iso.slice(0, 16).replace('T', ' ') : '–')

export const duration = (s?: number | null) =>
  s == null ? '–' : s < 60 ? `${s} s` : `${Math.floor(s / 60)} min ${s % 60} s`

/** Short, plain names for rule codes where the code itself reads badly. */
const RULE_LABELS: Record<string, string> = {
  CUST_CODE_UNIQUE: 'Code already used',
  CUST_DOB_REQUIRED: 'Birth date required',
  CUST_DOB_RANGE: 'Birth date range',
}

/** CUST_EMAIL_FORMAT -> "Email format" */
export const ruleLabel = (code: string) => {
  if (RULE_LABELS[code]) return RULE_LABELS[code]
  const t = code.replace(/^CUST_/, '').replace(/_/g, ' ').toLowerCase()
  return t.charAt(0).toUpperCase() + t.slice(1)
}

/** What each row status means, and its colour, everywhere in the app. */
export const ROW_STATUS: Record<string, { label: string; color: string }> = {
  PROCESSED: { label: 'Loaded', color: 'var(--ok)' },
  VALID: { label: 'Valid, not loaded yet', color: 'var(--blue)' },
  WARNING: { label: 'Warning, not loaded yet', color: 'var(--warn)' },
  INVALID: { label: 'Invalid', color: 'var(--bad)' },
  DUPLICATE: { label: 'Held as duplicate', color: 'var(--dup)' },
  FAILED: { label: 'Failed to load', color: 'var(--fail)' },
  NEW: { label: 'Not checked yet', color: 'var(--muted)' },
}

export const STEP_LABELS: Record<string, string> = {
  import: 'Import file into staging',
  validate: 'Check validation rules',
  detect_duplicates: 'Find duplicates',
  process: 'Load to customer master',
}
