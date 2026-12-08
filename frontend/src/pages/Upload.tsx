import { useRef, useState, type DragEvent } from 'react'
import { Link } from 'react-router-dom'
import { api, ApiError, type PipelineResult, type PipelineStep } from '../api'
import { num, pct, STEP_LABELS } from '../format'
import { OutcomeBar, StatusBadge } from '../ui'

const STEPS = ['import', 'validate', 'detect_duplicates', 'process']

interface Failure { message: string; batchId?: number; failedStep?: string; steps: PipelineStep[] }

export default function Upload() {
  const [file, setFile] = useState<File | null>(null)
  const [name, setName] = useState('')
  const [dragging, setDragging] = useState(false)
  const [running, setRunning] = useState(false)
  const [result, setResult] = useState<PipelineResult | null>(null)
  const [failure, setFailure] = useState<Failure | null>(null)
  const input = useRef<HTMLInputElement>(null)

  const choose = (f: File | undefined) => {
    if (!f) return
    if (!/\.(json|csv)$/i.test(f.name)) {
      setFailure({ message: 'Choose a .json or .csv file.', steps: [] })
      return
    }
    setFile(f)
    setName(f.name.replace(/\.(json|csv)$/i, ''))
    setResult(null)
    setFailure(null)
  }

  const onDrop = (e: DragEvent) => {
    e.preventDefault()
    setDragging(false)
    choose(e.dataTransfer.files[0])
  }

  const run = async () => {
    if (!file) return
    setRunning(true)
    setResult(null)
    setFailure(null)
    try {
      setResult(await api.runPipeline(file, name.trim() || undefined))
    } catch (e) {
      const d = e instanceof ApiError && e.detail && typeof e.detail === 'object'
        ? (e.detail as { batch_id?: number; failed_step?: string; steps?: PipelineStep[] }) : {}
      setFailure({ message: e instanceof Error ? e.message : String(e), batchId: d.batch_id,
                   failedStep: d.failed_step, steps: d.steps ?? [] })
    } finally {
      setRunning(false)
    }
  }

  const stepState = (step: string) => {
    const done = (result?.steps ?? failure?.steps ?? []).find((s) => s.step === step)
    if (done) return { cls: 'done', text: `${done.seconds.toFixed(2)} s` }
    if (failure?.failedStep === step) return { cls: 'failed', text: 'failed' }
    if (running) return { cls: 'running', text: 'running…' }
    if (failure) return { cls: 'skipped', text: 'not run' }
    return { cls: 'todo', text: '' }
  }

  const s = result?.summary

  return (
    <>
      <div className="page-head">
        <h1>Upload customers</h1>
        <p className="lede">Drop a .json or .csv file. It is imported, checked against every rule, compared for duplicates and the clean rows are loaded, in one go.</p>
      </div>

      <div className="grid2 upload">
        <div className="panel">
          <div className={`drop${dragging ? ' over' : ''}${file ? ' has' : ''}`}
               onDragOver={(e) => { e.preventDefault(); setDragging(true) }}
               onDragLeave={() => setDragging(false)} onDrop={onDrop}
               onClick={() => input.current?.click()} role="button" tabIndex={0}
               onKeyDown={(e) => { if (e.key === 'Enter' || e.key === ' ') input.current?.click() }}>
            <svg viewBox="0 0 48 48" aria-hidden="true"><path d="M14 30v8h20v-8M24 10v20M16 18l8-8 8 8" fill="none" stroke="currentColor" strokeWidth="3" strokeLinecap="round" strokeLinejoin="round" /></svg>
            {file ? <><b>{file.name}</b><span className="muted">{num(Math.round(file.size / 1024))} KB · click to choose another</span></>
                  : <><b>Drop a file here or click to choose</b><span className="muted">.json or .csv, up to 20 MB</span></>}
            <input ref={input} type="file" accept=".json,.csv" hidden onChange={(e) => choose(e.target.files?.[0])} />
          </div>

          <label className="field" htmlFor="batch-name">Batch name</label>
          <input id="batch-name" className="input" value={name} onChange={(e) => setName(e.target.value)}
                 placeholder="e.g. November customers" maxLength={200} />

          <button className="btn primary wide" disabled={!file || running} onClick={run}>
            {running ? 'Running…' : 'Run pipeline'}
          </button>
          <p className="muted small">
            Try <span className="mono">sample-data/customers_new.csv</span>: 100 customers not loaded yet.
            Uploading a file again shows the other side: its customers are recognised as already existing.
          </p>
        </div>

        <div className="panel">
          <h2>Steps</h2>
          <p className="muted small">Each step is a PL/SQL procedure. They run in this order and stop at the first problem; the time each one took appears here.</p>
          <ol className="steps">
            {STEPS.map((step) => {
              const st = stepState(step)
              return <li key={step} className={st.cls}><span>{STEP_LABELS[step]}</span><small>{st.text}</small></li>
            })}
          </ol>

          {failure && (
            <div className="alert" role="alert">
              <b>{failure.failedStep ? `${STEP_LABELS[failure.failedStep]} failed.` : 'Could not run.'}</b> {failure.message}
              {failure.batchId && <div><Link to={`/batches/${failure.batchId}`}>Open batch #{failure.batchId} →</Link></div>}
            </div>
          )}

          {s && result && (
            <div className="result">
              <div className="result-head">
                <h3>Batch #{result.batch_id}</h3>
                <StatusBadge status={s.batch_status} />
              </div>
              <p><b>{num(s.rows_processed)}</b> of {num(s.staged_rows)} rows loaded ({pct(s.success_pct)}).</p>
              <OutcomeBar segments={[
                { key: 'l', label: 'Loaded', value: s.rows_processed, color: 'var(--ok)' },
                { key: 'i', label: 'Invalid', value: s.rows_invalid, color: 'var(--bad)' },
                { key: 'd', label: 'Held as duplicate', value: s.rows_duplicate, color: 'var(--dup)' },
                { key: 'f', label: 'Failed to load', value: s.rows_failed, color: 'var(--fail)' },
              ]} />
              <Link className="btn primary" to={`/batches/${result.batch_id}`}>See findings and duplicates →</Link>
            </div>
          )}
        </div>
      </div>
    </>
  )
}
