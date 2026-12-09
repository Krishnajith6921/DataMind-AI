import { Link } from 'react-router-dom'
import { Bar, BarChart, CartesianGrid, Cell, Legend, ResponsiveContainer, Tooltip, XAxis, YAxis } from 'recharts'
import { api } from '../api'
import { num, pct, ruleLabel, when } from '../format'
import { useAsync } from '../hooks'
import { ErrorBox, Kpi, Loading, OutcomeBar, Panel, StatusBadge } from '../ui'

const tooltipStyle = { background: 'var(--bg)', border: '1px solid var(--rule)', borderRadius: 6, color: 'var(--ink)' }

export default function Overview() {
  const { data, error, loading, reload } = useAsync(api.overview, [])
  if (error) return <ErrorBox message={error} onRetry={reload} />
  if (loading || !data) return <Loading />

  const t = data.totals
  const loadedPct = t.records ? Math.round((t.loaded * 100) / t.records) : 0
  const waiting = Math.max(0, t.records - t.loaded - t.invalid - t.duplicates - t.failed)
  const rules = data.findings_by_rule.map((r) => ({ ...r, label: ruleLabel(r.rule_code) }))
  // batches without rows (e.g. cancelled before upload) stay in the table, not in the chart
  const recent = [...data.recent_batches].reverse().filter((b) => b.staged_rows > 0).map((b) => ({
    name: `#${b.batch_id}`, Loaded: b.rows_processed, Invalid: b.rows_invalid, Duplicate: b.rows_duplicate,
  }))

  return (
    <>
      <div className="page-head">
        <h1>Data quality overview</h1>
        <p className="lede">
          {t.records
            ? `${loadedPct}% of the ${num(t.records)} records received were loaded into the customer master. `
              + `${num(t.invalid)} broke a validation rule and ${num(t.duplicates)} are held as possible duplicates.`
            : 'No records yet. Upload a customer file to start.'}
        </p>
      </div>

      <div className="kpis">
        <Kpi label="Customers in master" value={t.customers} />
        <Kpi label="Records received" value={t.records} note={`${num(t.batches)} batches`} />
        <Kpi label="Loaded" value={t.loaded} note={`${loadedPct}% of received`} />
        <Kpi label="Rejected by rules" value={t.invalid} />
        <Kpi label="Held as duplicates" value={t.duplicates}
             note={t.pending_reviews ? `${num(t.pending_reviews)} groups to review` : 'all reviewed'} />
        <Kpi label="Open incidents" value={t.open_incidents} />
      </div>

      <div className="grid2">
        <Panel title="Where every record ended up">
          <OutcomeBar segments={[
            { key: 'loaded', label: 'Loaded', value: t.loaded, color: 'var(--ok)' },
            { key: 'invalid', label: 'Rejected by rules', value: t.invalid, color: 'var(--bad)' },
            { key: 'dup', label: 'Held as duplicate', value: t.duplicates, color: 'var(--dup)' },
            { key: 'failed', label: 'Failed to load', value: t.failed, color: 'var(--fail)' },
            { key: 'waiting', label: 'Not finished yet', value: waiting, color: 'var(--muted)' },
          ]} />

          <h2 className="sub">Batches by status</h2>
          <ul className="status-list">
            {data.batches_by_status.map((s) => (
              <li key={s.batch_status}>
                <Link to={`/batches?status=${s.batch_status}`}><StatusBadge status={s.batch_status} /></Link>
                <span className="status-track"><i style={{ width: `${(s.batches / Math.max(1, t.batches)) * 100}%` }} /></span>
                <b>{num(s.batches)}</b>
              </li>
            ))}
          </ul>
        </Panel>

        <Panel title="Findings by rule">
          {rules.length === 0 ? <p className="muted">No findings yet.</p> : (
            <div className="chart" style={{ height: Math.max(180, rules.length * 34 + 30) }}>
              <ResponsiveContainer>
                <BarChart data={rules} layout="vertical" margin={{ top: 0, right: 44, left: 0, bottom: 0 }}>
                  <CartesianGrid horizontal={false} stroke="var(--rule)" />
                  <XAxis type="number" allowDecimals={false} tick={{ fill: 'var(--soft)', fontSize: 12 }} stroke="var(--rule)" />
                  <YAxis type="category" dataKey="label" width={150} tick={{ fill: 'var(--ink)', fontSize: 13 }} stroke="var(--rule)" />
                  <Tooltip cursor={{ fill: 'var(--tint)' }} contentStyle={tooltipStyle}
                           formatter={(v: number, _n, p) => [num(v), p.payload.severity === 'WARNING' ? 'Warnings' : 'Errors']} />
                  <Bar dataKey="findings" radius={[0, 3, 3, 0]} label={{ position: 'right', fill: 'var(--ink)', fontSize: 12 }}>
                    {rules.map((r) => <Cell key={r.rule_code} fill={r.severity === 'WARNING' ? 'var(--warn)' : 'var(--bad)'} />)}
                  </Bar>
                </BarChart>
              </ResponsiveContainer>
            </div>
          )}
          <p className="muted small">Red = error (row rejected) · amber = warning (row still loaded)</p>
        </Panel>
      </div>

      <Panel title="Recent batches" aside={<Link to="/batches">All batches →</Link>}>
        {recent.length > 0 && (
          <div className="chart" style={{ height: 220 }}>
            <ResponsiveContainer>
              <BarChart data={recent} margin={{ top: 8, right: 8, left: -12, bottom: 0 }}>
                <CartesianGrid vertical={false} stroke="var(--rule)" />
                <XAxis dataKey="name" tick={{ fill: 'var(--soft)', fontSize: 12 }} stroke="var(--rule)" />
                <YAxis allowDecimals={false} tick={{ fill: 'var(--soft)', fontSize: 12 }} stroke="var(--rule)" />
                <Tooltip cursor={{ fill: 'var(--tint)' }} contentStyle={tooltipStyle} />
                <Legend wrapperStyle={{ fontSize: 13 }} />
                <Bar dataKey="Loaded" stackId="a" fill="var(--ok)" maxBarSize={72} />
                <Bar dataKey="Invalid" stackId="a" fill="var(--bad)" maxBarSize={72} />
                <Bar dataKey="Duplicate" stackId="a" fill="var(--dup)" maxBarSize={72} />
              </BarChart>
            </ResponsiveContainer>
          </div>
        )}
        <div className="scroll">
          <table className="stack">
            <thead><tr><th>Batch</th><th>Status</th><th className="r">Rows</th><th className="r">Loaded</th><th className="r">Success</th><th>Created</th></tr></thead>
            <tbody>
              {data.recent_batches.map((b) => (
                <tr key={b.batch_id}>
                  <td><Link to={`/batches/${b.batch_id}`}>#{b.batch_id} {b.batch_name}</Link></td>
                  <td><StatusBadge status={b.batch_status} /></td>
                  <td className="r">{num(b.staged_rows)}</td>
                  <td className="r">{num(b.rows_processed)}</td>
                  <td className="r">{pct(b.success_pct)}</td>
                  <td className="nowrap">{when(b.created_date)}</td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      </Panel>
    </>
  )
}
