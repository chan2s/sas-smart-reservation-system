import { useEffect } from 'react'
import { useLocation } from 'react-router-dom'

const SITE_ORIGIN = 'https://sasreserve.pgsytems.asia'
const SITE_TITLE = 'GSU RESERVE | NORSU-BSC Facility and Resource Reservation System'
const SITE_DESCRIPTION =
  'GSU RESERVE is a web-based facility and resource reservation system for Negros Oriental State University – Bayawan-Sta. Catalina Campus (NORSU-BSC), designed to streamline facility reservations and resource management.'
const SOCIAL_IMAGE = `${SITE_ORIGIN}/pwa-512x512.png`

type RouteMetadata = {
  title: string
  description: string
  keywords?: string
  indexable: boolean
}

const indexedRoutes: Record<string, RouteMetadata> = {
  '/': {
    title: SITE_TITLE,
    description: SITE_DESCRIPTION,
    keywords:
      'NORSU-BSC, campus facility reservations, university resource management, Bayawan-Sta. Catalina Campus',
    indexable: true,
  },
  '/about': {
    title: 'About GSU RESERVE | NORSU-BSC',
    description:
      'Learn how GSU RESERVE helps organizations explore campus facilities, submit reservation requests, and manage event resources at NORSU-BSC.',
    keywords:
      'about GSU RESERVE, NORSU-BSC, campus facilities, event resource management',
    indexable: true,
  },
}

const privateRouteTitles: Array<[RegExp, string]> = [
  [/^\/reserve$/, 'Choose a Reservation Type | GSU RESERVE'],
  [/^\/reserve\/internal$/, 'Internal Reservation Request | GSU RESERVE'],
  [/^\/reserve\/external$/, 'External Reservation Request | GSU RESERVE'],
  [/^\/track-reservation$/, 'Track a Reservation | GSU RESERVE'],
  [/^\/login$/, 'Sign In | GSU RESERVE'],
  [/^\/register$/, 'Register | GSU RESERVE'],
  [/^\/auth\/callback$/, 'Completing Sign In | GSU RESERVE'],
  [/^\/dashboard$/, 'Dashboard | GSU RESERVE'],
  [/^\/offline$/, 'Offline Reservations | GSU RESERVE'],
  [/^\/onboarding\/affiliation$/, 'Organization Affiliation | GSU RESERVE'],
  [/^\/facilities$/, 'Facilities | GSU RESERVE'],
  [/^\/facilities\/[^/]+$/, 'Facility Details | GSU RESERVE'],
  [/^\/facilities\/[^/]+\/resources$/, 'Facility Resources | GSU RESERVE'],
  [/^\/reservations$/, 'Reservations | GSU RESERVE'],
  [/^\/reservations\/new$/, 'Create a Reservation | GSU RESERVE'],
  [/^\/reservations\/[^/]+\/edit$/, 'Edit Reservation | GSU RESERVE'],
  [/^\/reservations\/[^/]+\/check-in$/, 'Reservation Check-In | GSU RESERVE'],
  [/^\/reservations\/[^/]+\/check-out$/, 'Reservation Check-Out | GSU RESERVE'],
  [/^\/reservations\/[^/]+$/, 'Reservation Details | GSU RESERVE'],
  [/^\/calendar$/, 'Reservation Calendar | GSU RESERVE'],
  [/^\/equipment$/, 'Equipment | GSU RESERVE'],
  [/^\/equipment\/[^/]+$/, 'Equipment Details | GSU RESERVE'],
  [/^\/analytics$/, 'Analytics | GSU RESERVE'],
  [/^\/reports$/, 'Reports | GSU RESERVE'],
  [/^\/notifications$/, 'Notifications | GSU RESERVE'],
  [/^\/settings$/, 'Account Settings | GSU RESERVE'],
  [/^\/help$/, 'Help | GSU RESERVE'],
  [/^\/audit-log$/, 'Audit Log | GSU RESERVE'],
  [/^\/organizations$/, 'Organizations | GSU RESERVE'],
  [/^\/admin\/users$/, 'User Administration | GSU RESERVE'],
  [/^\/admin\/approval-letter$/, 'Approval Letter Management | GSU RESERVE'],
  [/^\/admin\/login-activity$/, 'Login Activity | GSU RESERVE'],
]

function routeMetadata(pathname: string): RouteMetadata {
  const indexed = indexedRoutes[pathname]
  if (indexed) return indexed

  const route = privateRouteTitles.find(([pattern]) => pattern.test(pathname))
  return {
    title: route?.[1] ?? 'Page Not Found | GSU RESERVE',
    description: 'GSU RESERVE application page.',
    indexable: false,
  }
}

function setMeta(attribute: 'name' | 'property', key: string, content: string | null) {
  let element = document.head.querySelector<HTMLMetaElement>(`meta[${attribute}="${key}"]`)
  if (!content) {
    element?.remove()
    return
  }
  if (!element) {
    element = document.createElement('meta')
    element.setAttribute(attribute, key)
    document.head.appendChild(element)
  }
  element.content = content
}

function setCanonical(pathname: string | null) {
  let element = document.head.querySelector<HTMLLinkElement>('link[rel="canonical"]')
  if (!pathname) {
    element?.remove()
    return
  }
  if (!element) {
    element = document.createElement('link')
    element.rel = 'canonical'
    document.head.appendChild(element)
  }
  element.href = `${SITE_ORIGIN}${pathname === '/' ? '/' : pathname}`
}

/** Updates client-side route metadata while keeping application routes noindex by default. */
export function RouteMetadataManager() {
  const { pathname } = useLocation()

  useEffect(() => {
    const metadata = routeMetadata(pathname)
    const canonicalPath = metadata.indexable ? pathname : null
    const pageUrl = canonicalPath ? `${SITE_ORIGIN}${canonicalPath}` : null
    const robots = metadata.indexable ? 'index,follow' : 'noindex,nofollow'

    document.documentElement.lang = 'en'
    document.title = metadata.title
    setMeta('name', 'description', metadata.description)
    setMeta('name', 'keywords', metadata.keywords ?? null)
    setMeta('name', 'robots', robots)
    setMeta('name', 'googlebot', robots)
    setMeta('property', 'og:type', 'website')
    setMeta('property', 'og:site_name', 'GSU RESERVE')
    setMeta('property', 'og:locale', 'en_US')
    setMeta('property', 'og:title', metadata.title)
    setMeta('property', 'og:description', metadata.description)
    setMeta('property', 'og:url', pageUrl)
    setMeta('property', 'og:image', SOCIAL_IMAGE)
    setMeta('name', 'twitter:card', 'summary_large_image')
    setMeta('name', 'twitter:title', metadata.title)
    setMeta('name', 'twitter:description', metadata.description)
    setMeta('name', 'twitter:image', SOCIAL_IMAGE)
    setCanonical(canonicalPath)
  }, [pathname])

  return null
}
