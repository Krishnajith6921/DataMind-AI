import { useState } from 'react'
import { api, type DuplicateGroup, type DuplicateMember } from '../../api'
import { day, num, when } from '../../format'
import { useAsync } from '../../hooks'
import { Chips, ErrorBox, Loading } from '../../ui'

const FIELDS: [keyof NonNullable<DuplicateMember['match_evidence']>, string][] = [
  ['name', 'Name'], ['email', 'Email'], ['phone', 'Phone'], ['dob', 'Birth date'],
]

const STATUS_TEXT: Record<DuplicateGroup['group_status'], string> = {
  PENDING: 'To review',
  CONFIRMED: 'Same customer',
  REJECTED: 'Different customers',
}

function who(m: DuplicateMember) {
  return m.member_source === 'CUSTOMER' ? `Existing customer #${m.customer_id}` : `Row ${m.source_row_no}`
}

/** The two decision buttons (and an optional note) for one PENDING group. */
function ReviewBar({ group, onDone }: { group: DuplicateGroup; onDone: (message: string) => void }) {
  const [note, setNote] = useState('')
  const [busy, setBusy] = useState(false)
  const [error, setError] = useState<string | null>(null)

  const decide = async (decision: 'CONFIRMED' | 'REJECTED') => {
    setBusy(true)
    setError(null)
    try {
      const r = await api.reviewGroup(group.group_id, decision, note.trim())
      onDone(decision === 'CONFIRMED'
        ? `Group ${group.group_id}: marked as the same customer. The copy stays held and will not be loaded.`
        : `Group ${group.group_id}: marked as different customers. ${num(r.rows_released)} row(s) released`
          + (r.rows_loaded || r.rows_failed ? `, ${num(r.rows_loaded)} loaded now` : ', they load with the batch')
          + (r.rows_failed ? `, ${num(r.rows_failed)} could not be loaded (customer code already taken).` : '.'))
    } catch (e) {
      setError(e instanceof Error ? e.message : String(e))
    } finally {
      setBusy(false)
    }
  }

  return (
    <div className="review">
      <input className="input" placeholder="Note (optional), e.g. same person, new phone" maxLength={500}
             value={note} onChange={(e) => setNote(e.target.value)} aria-label={`Review note for group ${group.group_id}`} />
      <button className="btn" disabled={busy} onClick={() => decide('CONFIRMED')}>Same customer</button>
      <button className="btn primary" disabled={busy} onClick={() => decide('REJECTED')}>Different customers</button>
      {error && <div className="alert">{error}</div>}
    </div>
  )
}

export default function DuplicatesTab({ id, version, onChanged }: { id: number; version: number; onChanged: () => void }) {
  const [filter, setFilter] = useState('PENDING')
  const [message, setMessage] = useState<string | null>(null)
  const { data, error, loading, reload } = useAsync(() => api.duplicates(id), [id, version])

  if (error) return <ErrorBox message={error} onRetry={reload} />
  if (loading && !data) return <Loading />
  if (!data) return null
  if (data.group_count === 0) return <p className="muted empty">No duplicate groups. Either none were found, or detection has not run yet.</p>

  const count = (s: string) => data.groups.filter((g) => g.group_status === s).length
  const shown = data.groups.filter((g) => !filter || g.group_status === filter)

  return (
    <>
      <p className="muted">
        Rows are compared when they share a valid email or phone; name 40 + email 30 + phone 20 + birth date 10 points, 60 or more is a match.
        Copies are held until someone decides: <b>same customer</b> keeps them out, <b>different customers</b> loads them.
      </p>
      <Chips value={filter} onChange={setFilter} options={[
        { value: 'PENDING', label: `To review (${count('PENDING')})` },
        { value: 'CONFIRMED', label: `Same customer (${count('CONFIRMED')})` },
        { value: 'REJECTED', label: `Different customers (${count('REJECTED')})` },
        { value: '', label: `All (${data.group_count})` },
      ]} />
      {message && <div className="alert ok" role="status">{message}</div>}

      {shown.length === 0 ? <p className="muted empty">Nothing here. {filter === 'PENDING' && 'Every group has been reviewed.'}</p> : (
        <div className="groups">
          {shown.map((g) => (
            <article key={g.group_id} className="group">
              <header>
                <b>Group {g.group_id}</b>
                <span className={g.match_type === 'EXACT' ? 'tag exact' : 'tag'}>{g.match_type === 'EXACT' ? 'Exact' : 'Potential'}</span>
                <span className="score">best score {num(g.match_score)}</span>
                <span className={`gstatus g-${g.group_status.toLowerCase()}`}>{STATUS_TEXT[g.group_status]}</span>
                {g.reviewed_by && (
                  <span className="muted small">by {g.reviewed_by} · {when(g.reviewed_date)}{g.review_note ? ` · “${g.review_note}”` : ''}</span>
                )}
              </header>
              <div className="scroll">
                <table className="stack">
                  <thead><tr><th>Record</th><th>Name</th><th>Email</th><th>Phone</th><th>Born</th><th>Why it matched</th></tr></thead>
                  <tbody>
                    {g.members.map((m, i) => (
                      <tr key={i} className={m.member_role === 'ORIGINAL' ? 'orig' : ''}>
                        <td>
                          <b>{m.member_role === 'ORIGINAL' ? 'Original' : `Candidate · ${num(m.member_score)}`}</b>
                          <div className="muted small">{who(m)}{m.record_status ? ` · ${m.record_status.toLowerCase()}` : ''}</div>
                        </td>
                        <td>{m.customer_name ?? '–'}</td>
                        <td>{m.email ?? '–'}</td>
                        <td className="nowrap">{m.phone ?? '–'}</td>
                        <td className="nowrap">{day(m.date_of_birth)}</td>
                        <td>
                          {m.match_evidence ? (
                            <div className="evidence">
                              {FIELDS.map(([k, label]) => (
                                <span key={k} className={m.match_evidence![k] ? 'ev yes' : 'ev no'}>
                                  {m.match_evidence![k] ? '✓' : '✗'} {label}
                                </span>
                              ))}
                            </div>
                          ) : <span className="muted small">compared against</span>}
                        </td>
                      </tr>
                    ))}
                  </tbody>
                </table>
              </div>
              {g.group_status === 'PENDING' && (
                <ReviewBar group={g} onDone={(msg) => { setMessage(msg); onChanged() }} />
              )}
            </article>
          ))}
        </div>
      )}
    </>
  )
}
