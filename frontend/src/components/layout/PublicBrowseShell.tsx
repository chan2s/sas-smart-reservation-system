import { Link, NavLink } from 'react-router-dom'
import { BrandMark } from '@/components/auth/AuthPanel'
import { cn } from '@/lib/utils'

/** Public navigation and page width for the facility and equipment catalog. */
export function PublicBrowseShell({ children }: { children: React.ReactNode }) {
  return (
    <div className="min-h-screen bg-soft">
      <header className="sticky top-0 z-40 border-b border-line bg-white">
        <div className="mx-auto flex h-16 max-w-[1440px] items-center justify-between gap-4 px-4 sm:px-6 lg:px-10">
          <Link to="/" aria-label="GSU Reserve home" className="rounded-lg focus-ring">
            <BrandMark />
          </Link>
          <nav aria-label="Public navigation" className="flex items-center gap-4 sm:gap-7">
            {[
              { to: '/facilities', label: 'Facilities' },
              { to: '/equipment', label: 'Equipment' },
            ].map((item) => (
              <NavLink
                key={item.to}
                to={item.to}
                end
                className={({ isActive }) =>
                  cn(
                    'text-sm font-medium transition-colors',
                    isActive ? 'text-brand' : 'text-body hover:text-ink',
                  )
                }
              >
                {item.label}
              </NavLink>
            ))}
            <Link to="/reserve" className="hidden text-sm font-medium text-body hover:text-ink sm:inline">
              Reserve
            </Link>
            <Link to="/login" className="text-sm font-semibold text-brand hover:text-brand-dark">
              Staff login
            </Link>
          </nav>
        </div>
      </header>
      <main className="mx-auto w-full max-w-[1440px] px-4 py-8 sm:px-6 lg:px-10 lg:py-10">
        {children}
      </main>
      <footer className="border-t border-line bg-white px-4 py-6 text-center text-xs text-muted">
        GSU RESERVE · Facility and resource reservations
      </footer>
    </div>
  )
}
