import { useState } from 'react'
import { Link, useParams } from 'react-router-dom'
import { api, type BatchAction, type BatchSummary } from '../api'
import { duration, num, pct, ROW_STATUS, STEP_COUNTS, STEP_LABELS, when } from '../format'
import { useAsync } from '../hooks'
import { ErrorBox, Loading, OutcomeBar, StatusBadge } from '../ui'
import DuplicatesTab from './batch/DuplicatesTab'
import ErrorsTab from './batch/ErrorsTab'
import RowsTab from './batch/RowsTab'

type Tab = 'errors' | 'rows' | 'duplicates'

/** Which buttons a batch in a given status offers. */
function actionsFor(b: BatchSummary): { action: BatchAction; label: string; primary?: boolean }[] {
  switch (b.batch_status) {
    case 'UPLOADED': return [{ action: 'validate', label: 'Validate', primary: true }]
    case 'READY': return [
      { action: 'detect-duplicates', label: 'Detect duplicates' },
      { action: 'process', label: 'Load to customer master', primary: true },
    ]
    case 'FAILED':
    case 'PARTIAL': return [{ action: 'retry', label: 'Retry', primary: true }]
    default: return []
  }
}

/** Every run of every step for this batch, from DM_BATCH_DETAILS. */
function StepHistory({ id, version }: { id: number; version: number }) {
  const { data, error } = useAsync(() => api.steps(id), [id, version])
  if (error) return <p className="muted small">Step history unavailable: {error}</p>
  if (!data) return null
  if (data.items.length === 0) return <p className="muted small">No steps have run yet.</p>
  return (
    <ol className="history">
      {data.items.map((s) => {
        const [okLabel, badLabel] = STEP_COUNTS[s.step_name] ?? ['ok', 'failed']
        return (
          <li key={`${s.step_name}-${s.attempt_no}`} className={`h-${s.step_status.toLowerCase()}`}>
            <div>
              <b>{STEP_LABELS[s.step_name] ?? s.step_name}</b>
              {s.attempt_no > 1 && <span className="muted small"> · attempt {s.attempt_no}</span>}
              <div className="muted small">
                {num(s.success_count)} {okLabel}{badLabel && ` · ${num(s.failed_count)} ${badLabel}`}
                {s.step_status !== 'COMPLETED' && ` · ${s.step_status.toLowerCase()}`}
              </div>
            </div>
            <span className="nowrap muted small">{when(s.start_date)}</span>
            <span className="r nowrap">{duration(s.seconds)}</span>
          </li>
        )
      })}
    </ol>
  )
}

export default function BatchDetail() {
  const id = Number(useParams().id)
  const [version, setVersion] = useState(0)          // bump to reload everything after an action
  const [tab, setTab] = useState<Tab>('errors')
  const [busy, setBusy] = useState(false)
  const [actionError, setActionError] = useState<string | null>(null)
  const [file, setFile] = useState<File | null>(null)
  const { data: b, error, loading, reload } = useAsync(() => api.batch(id), [id, version])

  if (error) return <ErrorBox message={error} onRetry={reload} />
  if (loading && !b) return <Loading />
  if (!b) return null

  const act = async (fn: () => Promise<unknown>) => {
    setBusy(true)
    setActionError(null)
    try {
      await fn()
      setVersion((v) => v + 1)
    } catch (e) {
      setActionError(e instanceof Error ? e.message : String(e))
    } finally {
      setBusy(false)
    }
  }

  const canCancel = (b.next_allowed_statuses ?? '').split(',').includes('CANCELLED')
  const facts: [string, string][] = [
    ['Source', b.source_name],
    ['File', b.source_file_name ?? '–'],
    ['Created', `${when(b.created_date)} by ${b.created_by}`],
    ['Started', when(b.start_date)],
    ['Finished', when(b.end_date)],
    ['Work time', duration(b.processing_seconds)],
    ['Elapsed (incl. waiting)', duration(b.duration_seconds)],
    ['Step attempts', num(b.attempts)],
    ['Correlation id', b.correlation_id ?? '–'],
  ]

  return (
    <>
      <p className="crumb"><Link to="/batches">← Batches</Link></p>
      <div className="page-head row">
        <div>
          <h1>#{b.batch_id} {b.batch_name}</h1>
          <p className="lede">
            <StatusBadge status={b.batch_status} />{' '}
            {b.staged_rows
              ? <><b>{num(b.rows_processed)}</b> of {num(b.staged_rows)} rows loaded ({pct(b.success_pct)})</>
              : 'No rows yet'}
          </p>
        </div>
        <div className="actions">
          {actionsFor(b).map((a) => (
            <button key={a.action} className={a.primary ? 'btn primary' : 'btn'} disabled={busy}
                    onClick={() => act(() => api.action(id, a.action))}>{a.label}</button>
          ))}
          {canCancel && (
            <button className="btn danger" disabled={busy}
                    onClick={() => window.confirm(`Cancel batch #${id}? This cannot be undone.`)
                      && act(() => api.setStatus(id, 'CANCELLED'))}>Cancel batch</button>
          )}
        </div>
      </div>

      {b.batch_status === 'CREATED' && (
        <div className="panel inline-upload">
          <span>This batch has no data yet. Upload a .json or .csv file:</span>
          <input type="file" accept=".json,.csv" onChange={(e) => setFile(e.target.files?.[0] ?? null)} />
          <button className="btn primary" disabled={!file || busy} onClick={() => file && act(() => api.upload(id, file))}>Upload</button>
        </div>
      )}
      {busy && <p className="muted loading">Working…</p>}
      {actionError && <ErrorBox message={actionError} />}
      {b.error_message && <div className="alert warn"><b>Note from the last run:</b> {b.error_message}</div>}

      <div className="grid2 detail">
        <section className="panel">
          <h2>Rows by outcome</h2>
          <OutcomeBar segments={Object.entries({
            PROCESSED: b.rows_processed, VALID: b.rows_valid, WARNING: b.rows_warning, INVALID: b.rows_invalid,
            DUPLICATE: b.rows_duplicate, FAILED: b.rows_failed, NEW: b.rows_new,
          }).map(([k, v]) => ({ key: k, label: ROW_STATUS[k].label, value: v, color: ROW_STATUS[k].color }))} />
          <h2 className="sub">Step history</h2>
          <StepHistory id={id} version={version} />
        </section>
        <section className="panel">
          <h2>Details</h2>
          <dl className="facts">
            {facts.map(([k, v]) => <div key={k}><dt>{k}</dt><dd className={k === 'Correlation id' ? 'mono' : ''}>{v}</dd></div>)}
          </dl>
        </section>
      </div>

      <div className="tabs" role="tablist">
        {([['errors', `Findings (${num(b.validation_errors + b.validation_warnings)})`],
           ['rows', `Rows (${num(b.staged_rows)})`],
           ['duplicates', b.pending_reviews
             ? `Duplicates (${num(b.pending_reviews)} to review)`
             : `Duplicates (${num(b.rows_duplicate)} held)`]] as [Tab, string][]).map(([t, label]) => (
          <button key={t} role="tab" aria-selected={tab === t} className={tab === t ? 'tab on' : 'tab'} onClick={() => setTab(t)}>{label}</button>
        ))}
      </div>
      <div className="panel flush-top">
        {tab === 'errors' && <ErrorsTab id={id} version={version} />}
        {tab === 'rows' && <RowsTab id={id} version={version} />}
        {tab === 'duplicates' && <DuplicatesTab id={id} version={version} onChanged={() => setVersion((v) => v + 1)} />}
      </div>
    </>
  )
}
