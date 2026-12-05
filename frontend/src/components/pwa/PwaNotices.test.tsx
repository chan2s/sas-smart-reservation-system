import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { act, cleanup, fireEvent, render, screen } from '@testing-library/react'
import { ANDROID_APP_DOWNLOAD_URL } from '@/components/apps/AndroidAppPromotion'

const state = vi.hoisted(() => ({
  current: {} as Record<string, unknown>,
}))

vi.mock('@/hooks/usePwa', () => ({
  usePwa: () => state.current,
}))

import { PwaNotices } from './PwaNotices'

function renderNotices(overrides: Record<string, unknown> = {}) {
  state.current = {
    offlineReady: false,
    updateAvailable: false,
    acceptUpdate: vi.fn(),
    dismissUpdate: vi.fn(),
    ...overrides,
  }
  return render(<PwaNotices />)
}

function advanceNoticeDelay() {
  act(() => vi.advanceTimersByTime(1500))
}

function setUserAgent(userAgent: string, platform = '') {
  Object.defineProperty(navigator, 'userAgent', { configurable: true, value: userAgent })
  Object.defineProperty(navigator, 'platform', { configurable: true, value: platform })
}

beforeEach(() => {
  vi.useFakeTimers()
  localStorage.clear()
  setUserAgent('Mozilla/5.0 (Windows NT 10.0; Win64; x64) Chrome/126.0', 'Win32')
})

afterEach(() => {
  vi.useRealTimers()
  cleanup()
  localStorage.clear()
})

describe('PwaNotices Android app promotion', () => {
  it('shows the native app promotion and direct APK link after the existing delay', () => {
    renderNotices()
    expect(screen.queryByText('Install GSU Reserve Mobile App')).toBeNull()

    advanceNoticeDelay()

    expect(screen.getByText('GSU RESERVE ANDROID APP')).toBeInTheDocument()
    expect(screen.getByText('Get convenient access to facility reservations, reservation tracking, and other supported mobile features.')).toBeInTheDocument()
    expect(screen.getByRole('link', { name: 'Download APK' })).toHaveAttribute('href', ANDROID_APP_DOWNLOAD_URL)
    expect(screen.getByRole('button', { name: 'Dismiss Android app download notice' })).toBeInTheDocument()
  })

  it('remembers dismissal for the existing cooldown period', () => {
    renderNotices()
    advanceNoticeDelay()
    fireEvent.click(screen.getByRole('button', { name: 'Dismiss Android app download notice' }))
    expect(screen.queryByText('Install GSU Reserve Mobile App')).toBeNull()
    expect(localStorage.getItem('sas_pwa_install_dismissed_at')).not.toBeNull()

    cleanup()
    renderNotices()
    advanceNoticeDelay()
    expect(screen.queryByText('Install GSU Reserve Mobile App')).toBeNull()
  })

  it('does not offer an Android APK action to iPhone users', () => {
    setUserAgent('Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) Safari/604.1')
    renderNotices()
    advanceNoticeDelay()
    expect(screen.queryByRole('link', { name: 'Download APK' })).toBeNull()
    expect(screen.getByText(/iPhone and iPad users can continue using the website/i)).toBeInTheDocument()
  })
})

describe('PwaNotices service worker update notice', () => {
  it('still displays an available update immediately', () => {
    renderNotices({ updateAvailable: true })
    expect(screen.getByText('A new version is available.')).toBeInTheDocument()
  })
})
