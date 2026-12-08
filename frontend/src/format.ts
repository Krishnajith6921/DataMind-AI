// Small display helpers shared by every page.

export const num = (v: number | null | undefined) => (v ?? 0).toLocaleString('en-IN')

export const pct = (v: number | null | undefined) => (v == null ? '–' : `${Math.round(v)}%`)

/** "2026-12-08T21:18:00.123" -> "2026-12-08" */
export const day = (iso?: string | null) => (iso ? iso.slice(0, 10) : '–')

/** "2026-12-08T21:18:00.123" -> "2026-12-08 21:18" */
export const when = (iso?: string | null) => (iso ? iso.slice(0, 16).replace('T', ' ') : '–')

/** 0.07 -> "0.07 s", 42 -> "42 s", 754 -> "12 min 34 s", 82898 -> "23 h 1 min", 200000 -> "2 d 7 h" */
export const duration = (s?: number | null) => {
  if (s == null) return '–'
  if (s < 0.01) return '< 0.01 s'   // ran, but faster than we can show
  if (s < 10) return `${Number(s.toFixed(2))} s`
  if (s < 60) return `${Math.round(s)} s`
  const t = Math.round(s)
  if (t < 3600) return `${Math.floor(t / 60)} min ${t % 60} s`
  if (t < 86400) return `${Math.floor(t / 3600)} h ${Math.floor((t % 3600) / 60)} min`
  return `${Math.floor(t / 86400)} d ${Math.floor((t % 86400) / 3600)} h`
}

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
  // the same steps as stored in DM_BATCH_DETAILS.STEP_NAME
  UPLOAD: 'Import file into staging',
  VALIDATE: 'Check validation rules',
  DEDUPLICATE: 'Find duplicates',
  PROCESS: 'Load to customer master',
}

/** What the three counts of a step run mean, per step. */
export const STEP_COUNTS: Record<string, [string, string]> = {
  UPLOAD: ['rows staged', ''],
  VALIDATE: ['passed', 'invalid'],
  DEDUPLICATE: ['groups', 'rows held'],
  PROCESS: ['loaded', 'failed'],
}
