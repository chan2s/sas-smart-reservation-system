import { PublicNavigation } from '@/components/landing/LandingNav'

/** Public navigation and page width for the facility and equipment catalog. */
export function PublicBrowseShell({ children }: { children: React.ReactNode }) {
  return (
    <div className="min-h-screen bg-soft">
      <PublicNavigation />
      <main className="mx-auto w-full max-w-[1440px] px-4 pb-8 pt-28 sm:px-6 lg:px-10 lg:pb-10">
        {children}
      </main>
      <footer className="border-t border-line bg-white px-4 py-6 text-center text-xs text-muted">
        GSU RESERVE · Facility and resource reservations
      </footer>
    </div>
  )
}
