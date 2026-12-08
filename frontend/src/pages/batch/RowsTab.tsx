import { useState } from 'react'
import { api } from '../../api'
import { day, ROW_STATUS } from '../../format'
import { useAsync } from '../../hooks'
import { Chips, ErrorBox, Loading, Pager } from '../../ui'

const LIMIT = 50
const FILTERS = [{ value: '', label: 'All' }, ...Object.entries(ROW_STATUS).map(([k, v]) => ({ value: k, label: v.label }))]

export default function RowsTab({ id, version }: { id: number; version: number }) {
  const [status, setStatus] = useState('')
  const [offset, setOffset] = useState(0)
  const { data, error, loading, reload } = useAsync(
    () => api.rows(id, status || undefined, offset, LIMIT), [id, version, status, offset])

  return (
    <>
      <Chips options={FILTERS} value={status} onChange={(v) => { setStatus(v); setOffset(0) }} />
      {error ? <ErrorBox message={error} onRetry={reload} /> : loading && !data ? <Loading /> : !data ? null
        : data.items.length === 0 ? <p className="muted empty">No rows here.</p> : (
        <>
          <div className="scroll">
            <table className="stack">
              <thead><tr><th className="r">Row</th><th>Code</th><th>Name</th><th>Email</th><th>Phone</th><th>Type</th><th>Born</th><th>Status</th></tr></thead>
              <tbody>
                {data.items.map((r) => {
                  const st = ROW_STATUS[r.record_status] ?? { label: r.record_status, color: 'var(--muted)' }
                  return (
                    <tr key={r.source_row_no}>
                      <td className="r">{r.source_row_no}</td>
                      <td className="mono">{r.customer_code ?? '–'}</td>
                      <td>{r.customer_name?.trim() || <span className="muted">(blank)</span>}</td>
                      <td>{r.email ?? '–'}</td>
                      <td className="nowrap">{r.phone ?? '–'}</td>
                      <td>{r.customer_type ?? '–'}</td>
                      <td className="nowrap">{day(r.date_of_birth)}</td>
                      <td><span className="dot-label"><i style={{ background: st.color }} />{st.label}</span></td>
                    </tr>
                  )
                })}
              </tbody>
            </table>
          </div>
          <Pager offset={offset} limit={LIMIT} count={data.items.length} onChange={setOffset} />
        </>
      )}
    </>
  )
}
