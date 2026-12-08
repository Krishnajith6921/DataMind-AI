// Small reusable pieces of the interface.
import type { ReactNode } from 'react'
import { num } from './format'

export function StatusBadge({ status }: { status: string }) {
  return <span className={`badge b-${status.toLowerCase()}`}>{status}</span>
}

export function Kpi({ label, value, note }: { label: string; value: number; note?: string }) {
  return (
    <div className="kpi">
      <div className="kpi-label">{label}</div>
      <div className="kpi-value">{num(value)}</div>
      {note && <div className="kpi-note">{note}</div>}
    </div>
  )
}

export interface Segment { key: string; label: string; value: number; color: string }

/** One horizontal bar split into coloured parts, with a legend of exact numbers. */
export function OutcomeBar({ segments, thin = false, legend = true }: { segments: Segment[]; thin?: boolean; legend?: boolean }) {
  const shown = segments.filter((s) => s.value > 0)
  const total = shown.reduce((a, s) => a + s.value, 0)
  return (
    <div>
      <div className={thin ? 'obar thin' : 'obar'} role="img"
           aria-label={shown.map((s) => `${s.label} ${s.value}`).join(', ') || 'No rows'}>
        {total === 0 ? <span className="obar-empty" /> : shown.map((s) => (
          <span key={s.key} title={`${s.label}: ${num(s.value)}`}
                style={{ width: `${(s.value / total) * 100}%`, background: s.color }} />
        ))}
      </div>
      {legend && (
        <ul className="legend">
          {shown.map((s) => (
            <li key={s.key}>
              <i style={{ background: s.color }} />
              <span>{s.label}</span>
              <b>{num(s.value)}</b>
              <small>{Math.round((s.value / total) * 100)}%</small>
            </li>
          ))}
        </ul>
      )}
    </div>
  )
}

export function Loading({ what = 'Loading' }: { what?: string }) {
  return <p className="muted loading">{what}…</p>
}

export function ErrorBox({ message, onRetry }: { message: string; onRetry?: () => void }) {
  return (
    <div className="alert" role="alert">
      <b>Something went wrong.</b> {message}
      {onRetry && <button className="btn small" onClick={onRetry}>Try again</button>}
    </div>
  )
}

export function Panel({ title, aside, children }: { title: string; aside?: ReactNode; children: ReactNode }) {
  return (
    <section className="panel">
      <header className="panel-head"><h2>{title}</h2>{aside}</header>
      {children}
    </section>
  )
}

/** A row of toggle buttons, e.g. status filters. */
export function Chips({ options, value, onChange }: {
  options: { value: string; label: string }[]; value: string; onChange: (v: string) => void
}) {
  return (
    <div className="chips" role="group">
      {options.map((o) => (
        <button key={o.value || 'all'} className={o.value === value ? 'chip on' : 'chip'}
                aria-pressed={o.value === value} onClick={() => onChange(o.value)}>
          {o.label}
        </button>
      ))}
    </div>
  )
}

export function Pager({ offset, limit, count, onChange }: {
  offset: number; limit: number; count: number; onChange: (offset: number) => void
}) {
  if (offset === 0 && count < limit) return null
  return (
    <div className="pager">
      <button className="btn small" disabled={offset === 0} onClick={() => onChange(Math.max(0, offset - limit))}>Previous</button>
      <span className="muted">Rows {num(offset + 1)}–{num(offset + count)}</span>
      <button className="btn small" disabled={count < limit} onClick={() => onChange(offset + limit)}>Next</button>
    </div>
  )
}
