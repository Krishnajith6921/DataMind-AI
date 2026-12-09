// Typed client for the DataMind API. Every call goes to /api/..., which the
// Vite dev server forwards to FastAPI on port 8000.

export type BatchStatus =
  | 'CREATED' | 'UPLOADED' | 'VALIDATING' | 'READY' | 'PROCESSING'
  | 'COMPLETED' | 'PARTIAL' | 'FAILED' | 'CANCELLED'

export interface BatchListItem {
  batch_id: number
  batch_name: string
  source_name: string
  source_file_name: string | null
  batch_status: BatchStatus
  staged_rows: number
  rows_processed: number
  rows_valid: number
  rows_warning: number
  rows_invalid: number
  rows_duplicate: number
  rows_failed: number
  success_pct: number | null
  created_date: string
  end_date: string | null
  duration_seconds: number | null      // elapsed, including waiting between steps
  processing_seconds: number | null    // time the steps themselves ran
  next_allowed_statuses: string | null
}

export interface BatchSummary extends BatchListItem {
  total_records: number
  processed_records: number
  success_records: number
  failed_records: number
  warning_records: number
  rows_new: number
  validation_errors: number
  validation_warnings: number
  attempts: number
  pending_reviews: number
  open_incidents: number
  created_by: string
  start_date: string | null
  correlation_id: string | null
  error_message: string | null
}

export interface RuleCount {
  rule_code: string
  rule_name: string
  severity: 'ERROR' | 'WARNING'
  findings: number
}

export interface Overview {
  totals: {
    batches: number; records: number; loaded: number; warnings: number; invalid: number
    duplicates: number; failed: number; customers: number; open_incidents: number; pending_reviews: number
  }
  batches_by_status: { batch_status: BatchStatus; batches: number }[]
  findings_by_rule: RuleCount[]
  recent_batches: Pick<BatchListItem, 'batch_id' | 'batch_name' | 'batch_status' | 'staged_rows'
    | 'rows_processed' | 'rows_invalid' | 'rows_duplicate' | 'success_pct' | 'created_date'>[]
}

export interface Finding {
  source_row_no: number
  customer_code: string | null
  customer_name: string | null
  record_status: string
  rule_code: string
  severity: 'ERROR' | 'WARNING'
  error_message: string
}

export interface ErrorsPage { batch_id: number; total: number; by_rule: RuleCount[]; items: Finding[] }

export interface StagedRow {
  source_row_no: number
  customer_code: string | null
  customer_name: string | null
  email: string | null
  phone: string | null
  customer_type: string | null
  date_of_birth: string | null
  record_status: string
  processed_date: string | null
}

export interface Evidence { matched_with: string; name: boolean; email: boolean; phone: boolean; dob: boolean }

export interface DuplicateMember {
  member_role: 'ORIGINAL' | 'CANDIDATE'
  member_source: 'STAGING' | 'CUSTOMER'
  member_score: number | null
  match_evidence: Evidence | null
  source_row_no: number | null
  record_status: string | null
  customer_id: number | null
  customer_code: string | null
  customer_name: string | null
  email: string | null
  phone: string | null
  date_of_birth: string | null
}

export interface DuplicateGroup {
  group_id: number
  match_type: 'EXACT' | 'POTENTIAL'
  match_score: number
  group_status: 'PENDING' | 'CONFIRMED' | 'REJECTED'
  reviewed_by: string | null
  reviewed_date: string | null
  review_note: string | null
  members: DuplicateMember[]
}

export interface ReviewResult {
  group_id: number
  group_status: string
  rows_released: number
  rows_loaded: number
  rows_failed: number
  batch: BatchSummary
}

export interface StepRun {
  step_name: 'UPLOAD' | 'VALIDATE' | 'DEDUPLICATE' | 'PROCESS'
  attempt_no: number
  step_status: 'RUNNING' | 'COMPLETED' | 'PARTIAL' | 'FAILED'
  start_date: string
  end_date: string | null
  processed_count: number
  success_count: number
  failed_count: number
  error_message: string | null
  seconds: number | null
}

export interface PipelineStep { step: string; seconds: number }
export interface PipelineResult { batch_id: number; steps: PipelineStep[]; summary: BatchSummary }

/** An error answer from the API. `detail` is a string, or an object for /pipeline/run. */
export class ApiError extends Error {
  constructor(message: string, public status: number, public detail: unknown) {
    super(message)
  }
}

async function request<T>(path: string, init?: RequestInit): Promise<T> {
  let res: Response
  try {
    res = await fetch(`/api${path}`, init)
  } catch {
    throw new ApiError('Cannot reach the API. Is the FastAPI server running on port 8000?', 0, null)
  }
  const body = await res.json().catch(() => null)
  if (!res.ok) {
    const detail = body?.detail
    const message = typeof detail === 'string' ? detail
      : detail?.message ?? (res.status === 502 || res.status === 504
        ? 'Cannot reach the API. Is the FastAPI server running on port 8000?'
        : `Request failed (${res.status})`)
    throw new ApiError(message, res.status, detail)
  }
  return body as T
}

const post = <T>(path: string, body?: unknown) =>
  request<T>(path, {
    method: 'POST',
    headers: body === undefined ? undefined : { 'Content-Type': 'application/json' },
    body: body === undefined ? undefined : JSON.stringify(body),
  })

const query = (params: Record<string, string | number | undefined>) => {
  const q = new URLSearchParams()
  Object.entries(params).forEach(([k, v]) => { if (v !== undefined && v !== '') q.set(k, String(v)) })
  const s = q.toString()
  return s ? `?${s}` : ''
}

export type BatchAction = 'validate' | 'detect-duplicates' | 'process' | 'retry'

export const api = {
  health: () => request<{ status: string; database: string }>('/health'),
  overview: () => request<Overview>('/stats/overview'),
  batches: (status?: string) => request<BatchListItem[]>(`/batches${query({ status, limit: 200 })}`),
  batch: (id: number) => request<BatchSummary>(`/batches/${id}`),
  errors: (id: number, severity?: string, offset = 0, limit = 50) =>
    request<ErrorsPage>(`/batches/${id}/errors${query({ severity, offset, limit })}`),
  rows: (id: number, record_status?: string, offset = 0, limit = 50) =>
    request<{ items: StagedRow[] }>(`/batches/${id}/rows${query({ record_status, offset, limit })}`),
  steps: (id: number) => request<{ items: StepRun[] }>(`/batches/${id}/steps`),
  duplicates: (id: number) =>
    request<{ group_count: number; groups: DuplicateGroup[] }>(`/batches/${id}/duplicates`),
  reviewGroup: (groupId: number, decision: 'CONFIRMED' | 'REJECTED', note?: string) =>
    post<ReviewResult>(`/duplicate-groups/${groupId}/review`, { decision, note: note || null }),
  action: (id: number, action: BatchAction) => post<BatchSummary>(`/batches/${id}/${action}`),
  setStatus: (id: number, status: string) => post<BatchSummary>(`/batches/${id}/status`, { status }),
  upload: (id: number, file: File) => {
    const form = new FormData()
    form.append('file', file)
    return request<BatchSummary>(`/batches/${id}/upload`, { method: 'POST', body: form })
  },
  runPipeline: (file: File, batchName?: string) => {
    const form = new FormData()
    form.append('file', file)
    if (batchName) form.append('batch_name', batchName)
    return request<PipelineResult>('/pipeline/run', { method: 'POST', body: form })
  },
}
