import { api, type DuplicateMember } from '../../api'
import { day, num } from '../../format'
import { useAsync } from '../../hooks'
import { ErrorBox, Loading } from '../../ui'

const FIELDS: [keyof NonNullable<DuplicateMember['match_evidence']>, string][] = [
  ['name', 'Name'], ['email', 'Email'], ['phone', 'Phone'], ['dob', 'Birth date'],
]

function who(m: DuplicateMember) {
  return m.member_source === 'CUSTOMER' ? `Existing customer #${m.customer_id}` : `Row ${m.source_row_no}`
}

export default function DuplicatesTab({ id, version }: { id: number; version: number }) {
  const { data, error, loading, reload } = useAsync(() => api.duplicates(id), [id, version])

  if (error) return <ErrorBox message={error} onRetry={reload} />
  if (loading && !data) return <Loading />
  if (!data) return null
  if (data.group_count === 0) return <p className="muted empty">No duplicate groups. Either none were found, or detection has not run yet.</p>

  return (
    <>
      <p className="muted">
        {num(data.group_count)} groups. Rows are compared when they share an email or phone; name 40 + email 30 + phone 20 + birth date 10 points, 60 or more is a match.
        Candidates are held, not deleted, until someone reviews them.
      </p>
      <div className="groups">
        {data.groups.map((g) => (
          <article key={g.group_id} className="group">
            <header>
              <b>Group {g.group_id}</b>
              <span className={g.match_type === 'EXACT' ? 'tag exact' : 'tag'}>{g.match_type === 'EXACT' ? 'Exact' : 'Potential'}</span>
              <span className="score">best score {num(g.match_score)}</span>
              <span className="muted small">{g.group_status.toLowerCase()}</span>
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
          </article>
        ))}
      </div>
    </>
  )
}
