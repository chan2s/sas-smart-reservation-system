import { afterEach, describe, expect, it, vi } from 'vitest'
import { cleanup, render, screen } from '@testing-library/react'

vi.mock('react-router-dom', () => ({
  Link: ({ children, to }: { children: React.ReactNode; to: string }) => (
    <a href={to}>{children}</a>
  ),
  useNavigate: () => vi.fn(),
}))

vi.mock('@/hooks/useAuth', () => ({
  useAuth: () => ({ isViewOnly: false }),
}))

vi.mock('@/hooks/queries', () => ({
  useDashboardSummary: () => ({
    data: null,
    isLoading: false,
    isError: false,
    refetch: vi.fn(),
    isFetching: false,
  }),
  useFacilities: () => ({ data: [] }),
  useUtilization: () => ({ data: { facility: { facilities: [] } }, isError: false }),
}))

import { DashboardPage } from './DashboardPage'

afterEach(cleanup)

describe('DashboardPage', () => {
  it('renders the dashboard without alert-specific content', () => {
    render(<DashboardPage />)

    expect(screen.getByText('Manage your campus resources')).toBeTruthy()
    expect(screen.getAllByRole('button', { name: /create reservation/i })).toHaveLength(2)
  })
})
