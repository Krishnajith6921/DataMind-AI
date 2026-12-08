import { Link, useSearchParams } from 'react-router-dom'
import { api } from '../api'
import { duration, num, pct, when } from '../format'
import { useAsync } from '../hooks'
import { Chips, ErrorBox, Loading, OutcomeBar, StatusBadge } from '../ui'

const FILTERS = [
  { value: '', label: 'All' },
  { value: 'COMPLETED', label: 'Completed' },
  { value: 'PARTIAL', label: 'Partial' },
  { value: 'READY', label: 'Ready' },
  { value: 'UPLOADED', label: 'Uploaded' },
  { value: 'CREATED', label: 'Created' },
  { value: 'FAILED', label: 'Failed' },
  { value: 'CANCELLED', label: 'Cancelled' },
]

export default function Batches() {
  // the filter lives in the address (?status=COMPLETED), so links and the back button work
  const [params, setParams] = useSearchParams()
  const status = params.get('status') ?? ''
  const setStatus = (v: string) => setParams(v ? { status: v } : {})
  const { data, error, loading, reload } = useAsync(() => api.batches(status || undefined), [status])

  return (
    <>
      <div className="page-head row">
        <div>
          <h1>Batches</h1>
          <p className="lede">Every uploaded file is a batch. Open one to see its findings, rows and duplicates.</p>
        </div>
        <Link className="btn primary" to="/upload">Upload a file</Link>
      </div>

      <Chips options={FILTERS} value={status} onChange={setStatus} />

      {error ? <ErrorBox message={error} onRetry={reload} /> : loading || !data ? <Loading /> : data.length === 0 ? (
        <p className="muted empty">No batches{status ? ` with status ${status}` : ''} yet.</p>
      ) : (
        <div className="scroll panel flush">
          <table className="stack">
            <thead>
              <tr><th>Batch</th><th>Status</th><th className="r">Rows</th><th className="w-bar">Outcome</th><th className="r">Success</th><th>Created</th><th className="r">Work time</th></tr>
            </thead>
            <tbody>
              {data.map((b) => (
                <tr key={b.batch_id}>
                  <td>
                    <Link to={`/batches/${b.batch_id}`}>#{b.batch_id} {b.batch_name}</Link>
                    {b.source_file_name && <div className="muted small mono">{b.source_file_name}</div>}
                  </td>
                  <td><StatusBadge status={b.batch_status} /></td>
                  <td className="r">{num(b.staged_rows)}</td>
                  <td className="w-bar">
                    <OutcomeBar thin legend={false} segments={[
                      { key: 'l', label: 'Loaded', value: b.rows_processed, color: 'var(--ok)' },
                      { key: 'v', label: 'Valid', value: b.rows_valid, color: 'var(--blue)' },
                      { key: 'w', label: 'Warning', value: b.rows_warning, color: 'var(--warn)' },
                      { key: 'i', label: 'Invalid', value: b.rows_invalid, color: 'var(--bad)' },
                      { key: 'd', label: 'Duplicate', value: b.rows_duplicate, color: 'var(--dup)' },
                      { key: 'f', label: 'Failed', value: b.rows_failed, color: 'var(--fail)' },
                    ]} />
                  </td>
                  <td className="r">{pct(b.success_pct)}</td>
                  <td className="nowrap">{when(b.created_date)}</td>
                  <td className="r nowrap">{duration(b.processing_seconds)}</td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      )}
    </>
  )
}
