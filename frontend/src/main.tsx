import { StrictMode } from 'react'
import { createRoot } from 'react-dom/client'
import App from './App'
import './styles.css'

// On phones, tables with class "stack" become one card per row (see styles.css).
// Each cell then needs its column name, which is copied here from the table header.
new MutationObserver(() => {
  document.querySelectorAll<HTMLTableCellElement>('table.stack td:not([data-l])').forEach((cell) => {
    let index = 0
    let prev = cell.previousElementSibling
    while (prev) { index += (prev as HTMLTableCellElement).colSpan; prev = prev.previousElementSibling }
    cell.dataset.l = cell.closest('table')?.tHead?.rows[0]?.cells[index]?.textContent ?? ''
  })
}).observe(document.body, { childList: true, subtree: true })

createRoot(document.getElementById('root')!).render(
  <StrictMode>
    <App />
  </StrictMode>,
)
