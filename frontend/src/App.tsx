import { BrowserRouter, Link, NavLink, Route, Routes } from 'react-router-dom'
import { api } from './api'
import { useAsync } from './hooks'
import BatchDetail from './pages/BatchDetail'
import Batches from './pages/Batches'
import Overview from './pages/Overview'
import Upload from './pages/Upload'

/** Green dot when the API and Oracle answer, red when not. */
function Health() {
  const { data, error } = useAsync(api.health, [])
  const ok = !!data && !error
  return (
    <span className={ok ? 'health ok' : 'health'} title={ok ? data!.database : error ?? 'Checking…'}>
      <i />{ok ? 'Database connected' : error ? 'API offline' : 'Checking…'}
    </span>
  )
}

export default function App() {
  return (
    <BrowserRouter>
      <header className="top">
        <Link to="/" className="brand"><span className="logo">D</span>DataMind</Link>
        <nav>
          <NavLink to="/" end>Overview</NavLink>
          <NavLink to="/batches">Batches</NavLink>
          <NavLink to="/upload">Upload</NavLink>
        </nav>
        <Health />
      </header>
      <main className="page">
        <Routes>
          <Route path="/" element={<Overview />} />
          <Route path="/batches" element={<Batches />} />
          <Route path="/batches/:id" element={<BatchDetail />} />
          <Route path="/upload" element={<Upload />} />
          <Route path="*" element={<p className="muted empty">Page not found. <Link to="/">Go to the overview</Link></p>} />
        </Routes>
      </main>
    </BrowserRouter>
  )
}
