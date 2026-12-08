import { useState } from 'react'
import { api } from '../../api'
import { num, ruleLabel } from '../../format'
import { useAsync } from '../../hooks'
import { Chips, ErrorBox, Loading, Pager } from '../../ui'

const LIMIT = 50

export default function ErrorsTab({ id, version }: { id: number; version: number }) {
  const [severity, setSeverity] = useState('')
  const [offset, setOffset] = useState(0)
  const { data, error, loading, reload } = useAsync(
    () => api.errors(id, severity || undefined, offset, LIMIT), [id, version, severity, offset])

  if (error) return <ErrorBox message={error} onRetry={reload} />
  if (loading && !data) return <Loading />
  if (!data) return null
  if (data.by_rule.length === 0) return <p className="muted empty">No findings. Either every row passed, or the batch has not been validated yet.</p>

  const max = Math.max(...data.by_rule.map((r) => r.findings))
  return (
    <>
      <div className="rule-bars">
        {data.by_rule.map((r) => (
          <div key={r.rule_code} className="rule-bar">
            <span title={r.rule_name}>{ruleLabel(r.rule_code)}</span>
            <div><i style={{ width: `${(r.findings / max) * 100}%`, background: r.severity === 'WARNING' ? 'var(--warn)' : 'var(--bad)' }} /></div>
            <b>{num(r.findings)}</b>
          </div>
        ))}
      </div>

      <Chips value={severity} onChange={(v) => { setSeverity(v); setOffset(0) }} options={[
        { value: '', label: 'All' }, { value: 'ERROR', label: 'Errors' }, { value: 'WARNING', label: 'Warnings' }]} />

      <div className="scroll">
        <table className="stack">
          <thead><tr><th className="r">Row</th><th>Customer</th><th>Rule</th><th>Severity</th><th>Message</th></tr></thead>
          <tbody>
            {data.items.map((f, i) => (
              <tr key={`${f.source_row_no}-${f.rule_code}-${i}`}>
                <td className="r">{f.source_row_no}</td>
                <td>{f.customer_name?.trim() || <span className="muted">(no name)</span>}<div className="muted small mono">{f.customer_code ?? '–'}</div></td>
                <td>{ruleLabel(f.rule_code)}</td>
                <td><span className={f.severity === 'ERROR' ? 'sev err' : 'sev warn'}>{f.severity === 'ERROR' ? 'Error' : 'Warning'}</span></td>
                <td>{f.error_message}</td>
              </tr>
            ))}
          </tbody>
        </table>
      </div>
      <Pager offset={offset} limit={LIMIT} count={data.items.length} onChange={setOffset} />
    </>
  )
}
