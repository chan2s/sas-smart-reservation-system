import { render, screen } from '@testing-library/react'
import { MemoryRouter } from 'react-router-dom'
import { beforeEach, describe, expect, it, vi } from 'vitest'
import App from './App'

const auth = vi.hoisted(() => vi.fn())

vi.mock('@/hooks/useAuth', () => ({ useAuth: auth }))
vi.mock('@/components/seo/RouteMetadata', () => ({ RouteMetadataManager: () => null }))
vi.mock('@/components/offline/OfflineBanner', () => ({ OfflineBanner: () => null }))
vi.mock('@/components/pwa/PwaNotices', () => ({ PwaNotices: () => null }))
vi.mock('@/pages/facilities/FacilityDetailPage', () => ({
  FacilityDetailPage: () => <p>Facility details are public</p>,
}))
vi.mock('@/pages/facilities/FacilitiesPage', () => ({
  FacilitiesPage: () => <p>Facility catalog is public</p>,
}))
vi.mock('@/pages/equipment/EquipmentPage', () => ({
  EquipmentPage: () => <p>Equipment catalog is public</p>,
}))
vi.mock('@/pages/login/LoginPage', () => ({ LoginPage: () => <p>Staff login page</p> }))

describe('public browsing routes', () => {
  beforeEach(() => {
    auth.mockReturnValue({ user: null, loading: false, isStaff: false, isViewOnly: false })
  })

  it('opens facility details without an authenticated session', async () => {
    render(
      <MemoryRouter initialEntries={['/facilities/42']}>
        <App />
      </MemoryRouter>,
    )

    expect(await screen.findByText('Facility details are public')).toBeInTheDocument()
    expect(screen.getByRole('navigation', { name: 'Public navigation' })).toBeInTheDocument()
    expect(screen.queryByText('Staff login page')).not.toBeInTheDocument()
  })

  it('opens the facility catalog without an authenticated session', async () => {
    render(
      <MemoryRouter initialEntries={['/facilities']}>
        <App />
      </MemoryRouter>,
    )

    expect(await screen.findByText('Facility catalog is public')).toBeInTheDocument()
  })

  it('opens the equipment catalog without an authenticated session', async () => {
    render(
      <MemoryRouter initialEntries={['/equipment']}>
        <App />
      </MemoryRouter>,
    )

    expect(await screen.findByText('Equipment catalog is public')).toBeInTheDocument()
  })

  it('continues to protect administrative routes', async () => {
    render(
      <MemoryRouter initialEntries={['/admin/users']}>
        <App />
      </MemoryRouter>,
    )

    expect(await screen.findByText('Staff login page')).toBeInTheDocument()
  })
})
