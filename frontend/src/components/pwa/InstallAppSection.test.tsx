import { afterEach, describe, expect, it } from 'vitest'
import { cleanup, render, screen } from '@testing-library/react'
import { ANDROID_APP_DOWNLOAD_URL } from '@/components/apps/AndroidAppPromotion'
import { InstallAppSection } from './InstallAppSection'

function setUserAgent(userAgent: string, platform = '') {
  Object.defineProperty(navigator, 'userAgent', { configurable: true, value: userAgent })
  Object.defineProperty(navigator, 'platform', { configurable: true, value: platform })
}

afterEach(() => {
  cleanup()
  setUserAgent('Mozilla/5.0 (Windows NT 10.0; Win64; x64) Chrome/126.0', 'Win32')
})

describe('InstallAppSection', () => {
  it('shows the Android app details and direct APK link on desktop', () => {
    setUserAgent('Mozilla/5.0 (Windows NT 10.0; Win64; x64) Chrome/126.0', 'Win32')
    render(<InstallAppSection />)

    expect(ANDROID_APP_DOWNLOAD_URL).toBe('https://sasreserve.pgsytems.asia/downloads/gso-reserve.apk')
    expect(screen.getByRole('heading', { name: 'Install GSO Reserve Android App' })).toBeInTheDocument()
    expect(screen.getByText('Download the official Android application for convenient access to GSO Reserve.')).toBeInTheDocument()
    expect(screen.getByText('Supported platform: Android')).toBeInTheDocument()
    expect(screen.getByRole('link', { name: 'Download APK' })).toHaveAttribute('href', ANDROID_APP_DOWNLOAD_URL)
    expect(screen.getByText(/iPhone and iPad users can continue using the website/i)).toBeInTheDocument()
  })

  it('offers the APK download on Android', () => {
    setUserAgent('Mozilla/5.0 (Linux; Android 14; Pixel 8) Chrome/126.0')
    render(<InstallAppSection />)
    expect(screen.getByRole('link', { name: 'Download APK' })).toHaveAttribute('href', ANDROID_APP_DOWNLOAD_URL)
  })

  it('does not present the APK as an iOS installation', () => {
    setUserAgent('Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) Safari/604.1')
    render(<InstallAppSection />)
    expect(screen.queryByRole('link', { name: 'Download APK' })).toBeNull()
    expect(screen.getByText(/iPhone and iPad users can continue using the website/i)).toBeInTheDocument()
  })
})
