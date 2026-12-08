import { useCallback, useEffect, useState } from 'react'

interface AsyncState<T> {
  data?: T
  error?: string
  loading: boolean
}

/**
 * Runs an API call when the component appears (and again when `deps` change).
 * Returns { data, error, loading, reload }.
 */
export function useAsync<T>(fn: () => Promise<T>, deps: unknown[]) {
  const [state, setState] = useState<AsyncState<T>>({ loading: true })
  const [tick, setTick] = useState(0)

  useEffect(() => {
    let live = true // ignore answers that arrive after the page changed
    setState((s) => ({ ...s, loading: true, error: undefined }))
    fn()
      .then((data) => live && setState({ data, loading: false }))
      .catch((e: unknown) => live && setState({ error: e instanceof Error ? e.message : String(e), loading: false }))
    return () => { live = false }
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [...deps, tick])

  const reload = useCallback(() => setTick((t) => t + 1), [])
  return { ...state, reload }
}
