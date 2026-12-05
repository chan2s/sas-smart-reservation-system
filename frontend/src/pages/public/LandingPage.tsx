import { useEffect, useLayoutEffect, useRef, useState } from 'react'
import { Link } from 'react-router-dom'
import gsap from 'gsap'
import { ScrollTrigger } from 'gsap/ScrollTrigger'
import {
  ArrowRight,
  Building2,
  CalendarCheck,
  CalendarDays,
  Check,
  Clock,
  LayoutDashboard,
  Package,
  ShieldCheck,
} from 'lucide-react'
import { useEquipment, useEquipmentStats, useFacilities } from '@/hooks/queries'
import {
  equipmentPrimaryImageUrl,
  facilityPrimaryImageUrl,
  cn,
  formatCurrency,
  pluralizeUnit,
} from '@/lib/utils'
import { BrandMark } from '@/components/auth/AuthPanel'
import { ChatWidget } from '@/components/chatbot/ChatWidget'
import { LandingNav, MobileMenu } from '@/components/landing/LandingNav'
import { Eyebrow, Reveal, prefersReducedMotion } from '@/components/landing/LandingMotion'
import DepthCarousel from '@/components/facilities/DepthCarousel'
import type { Equipment, Facility } from '@/lib/types'

gsap.registerPlugin(ScrollTrigger)

/* ---------------------------------------------------------------------------
   Motion helpers
   --------------------------------------------------------------------------- */

function StaggeredHeading({
  lines,
  className,
  onDark = false,
}: {
  lines: string[]
  className?: string
  onDark?: boolean
}) {
  const ref = useRef<HTMLHeadingElement | null>(null)

  useLayoutEffect(() => {
    const element = ref.current
    if (!element) return
    if (prefersReducedMotion()) return

    const context = gsap.context(() => {
      gsap.fromTo(
        element.querySelectorAll('[data-line-inner]'),
        { opacity: 0, y: 44 },
        {
          opacity: 1,
          y: 0,
          duration: 0.9,
          stagger: 0.1,
          ease: 'power3.out',
          scrollTrigger: {
            trigger: element,
            start: 'top 82%',
            once: true,
          },
        },
      )
    }, element)
    return () => context.revert()
  }, [])

  return (
    <h2
      ref={ref}
      className={cn('font-bold tracking-tight', onDark ? 'text-white' : 'text-ink', className)}
    >
      {lines.map((line) => (
        <span key={line} className="block overflow-hidden">
          <span data-line-inner className="block">
            {line}
          </span>
        </span>
      ))}
    </h2>
  )
}

function facilityShowcaseImageUrl(facility: Facility): string | null {
  const imageUrl = facilityPrimaryImageUrl(facility)
  const fileName = imageUrl?.split(/[?#]/, 1)[0]?.split('/').pop() ?? ''
  const isScreenshotUpload = /^screenshot[_-]\d+\.(png|jpe?g|webp)$/i.test(fileName)

  // Older uploads named as browser screenshots are not venue photography. Keep
  // them out of the public showcase instead of presenting them as facility photos.
  return imageUrl && !isScreenshotUpload ? imageUrl : null
}

function equipmentPriceSummary(item: Equipment): string | null {
  if (item.pricing_method === 'PER_UNIT') {
    const amount = Number(item.unit_price) > 0 ? item.unit_price : item.price
    return Number(amount) > 0 ? `${formatCurrency(amount)} / ${item.unit}` : null
  }

  if (item.pricing_method === 'PACKAGE') {
    return Number(item.package_price) > 0
      ? `${formatCurrency(item.package_price)} / package`
      : null
  }

  const configuredRates = [
    { label: 'hour', amount: item.hourly_rate },
    { label: 'half day', amount: item.half_day_price },
    { label: 'day', amount: item.whole_day_price },
  ].filter((rate) => Number(rate.amount) > 0)

  if (configuredRates.length === 0) return null
  return configuredRates
    .map((rate) => `${formatCurrency(rate.amount)} / ${rate.label}`)
    .join(' · ')
}


/* ---------------------------------------------------------------------------
   Content
   --------------------------------------------------------------------------- */

const STEPS = [
  {
    number: '01',
    title: 'Choose your organization',
    description:
      'Select your organization type and submit a reservation request without creating an account.',
  },
  {
    number: '02',
    title: 'Plan your event',
    description:
      'Define the event type, date, time, and expected participants before you choose a space.',
  },
  {
    number: '03',
    title: 'Choose facilities & resources',
    description:
      'Pick the facility and the equipment your event needs, with availability checked in real time.',
  },
  {
    number: '04',
    title: 'Track your reservation',
    description:
      'Follow your request through approval, check-in, and completion — all from one place.',
  },
]

const HERO_BENEFITS = ['Facility reservations', 'Equipment management', 'Real-time availability']

/* ---------------------------------------------------------------------------
   Landing page
   --------------------------------------------------------------------------- */

export function LandingPage() {
  const { data: facilities, isLoading: facilitiesLoading } = useFacilities(undefined, true)
  const { data: equipment, isLoading: equipmentLoading } = useEquipment()
  const { data: stats } = useEquipmentStats()

  const [menuOpen, setMenuOpen] = useState(false)
  const closeMenu = () => setMenuOpen(false)

  const [navScrolled, setNavScrolled] = useState(false)

  useEffect(() => {
    const onScroll = () => setNavScrolled(window.scrollY > 24)
    onScroll()
    window.addEventListener('scroll', onScroll, { passive: true })
    return () => window.removeEventListener('scroll', onScroll)
  }, [])

  const activeFacilities = (facilities ?? []).filter((facility) => facility.is_active)
  const facilityCarouselItems = activeFacilities.map((facility) => ({
    id: facility.id,
    image: facilityShowcaseImageUrl(facility),
    alt: `${facility.name} facility`,
    label: facility.name,
  }))
  const [activeFacilityId, setActiveFacilityId] = useState<number | null>(null)
  const selectedFacility =
    activeFacilities.find((facility) => facility.id === activeFacilityId) ?? activeFacilities[0]

  const equipmentItems = (equipment ?? []).filter((item) => item.is_active)
  const equipmentCarouselItems = equipmentItems.map((item) => ({
    id: item.id,
    image: equipmentPrimaryImageUrl(item),
    alt: `${item.name} equipment`,
    label: item.name,
  }))
  const [activeEquipmentId, setActiveEquipmentId] = useState<number | null>(null)
  const selectedEquipment =
    equipmentItems.find((item) => item.id === activeEquipmentId) ?? equipmentItems[0]

  const rootRef = useRef<HTMLDivElement | null>(null)
  const [activeSection, setActiveSection] = useState('overview')

  useLayoutEffect(() => {
    const root = rootRef.current
    if (!root) return

    const sections = Array.from(root.querySelectorAll<HTMLElement>('section[id]'))
    const navObserver = new IntersectionObserver(
      (entries) => {
        for (const entry of entries) {
          if (entry.isIntersecting) setActiveSection(entry.target.id)
        }
      },
      { rootMargin: '-40% 0px -50% 0px' },
    )
    sections.forEach((section) => navObserver.observe(section))

    if (prefersReducedMotion()) {
      return () => navObserver.disconnect()
    }

    const context = gsap.context(() => {
      const overviewHeading = root.querySelector<HTMLElement>('[data-overview-heading]')
      if (overviewHeading) {
        gsap.fromTo(
          overviewHeading,
          { autoAlpha: 0, y: 16 },
          {
            autoAlpha: 1,
            y: 0,
            duration: 0.65,
            ease: 'power3.out',
            scrollTrigger: {
              trigger: '[data-overview-intro]',
              start: 'top 80%',
              once: true,
            },
          },
        )
      }

      const overviewFeatures = root.querySelectorAll<HTMLElement>('[data-overview-feature]')
      if (overviewFeatures.length > 0) {
        gsap.fromTo(
          overviewFeatures,
          { autoAlpha: 0, y: 18 },
          {
            autoAlpha: 1,
            y: 0,
            duration: 0.65,
            stagger: 0.12,
            ease: 'power3.out',
            scrollTrigger: {
              trigger: '[data-overview-features]',
              start: 'top 82%',
              once: true,
            },
          },
        )
      }

      root.querySelectorAll<HTMLElement>('[data-clip-reveal]').forEach((media) => {
        gsap.fromTo(
          media,
          { clipPath: 'inset(0 100% 0 0)' },
          {
            clipPath: 'inset(0 0% 0 0)',
            duration: 1.1,
            ease: 'power3.inOut',
            scrollTrigger: {
              trigger: media,
              start: 'top 80%',
              once: true,
            },
          },
        )
      })

      const steps = root.querySelectorAll<HTMLElement>('[data-step]')
      if (steps.length > 0) {
        gsap.fromTo(
          steps,
          { opacity: 0, y: 40 },
          {
            opacity: 1,
            y: 0,
            duration: 0.8,
            stagger: 0.12,
            ease: 'power3.out',
            scrollTrigger: {
              trigger: '[data-steps-list]',
              start: 'top 80%',
              once: true,
            },
          },
        )
      }

    }, root)

    return () => {
      navObserver.disconnect()
      context.revert()
    }
  }, [])

  return (
    <div ref={rootRef} className="bg-white text-ink">
      {/* Sticky premium navigation */}
      <LandingNav
        activeSection={activeSection}
        scrolled={navScrolled}
        menuOpen={menuOpen}
        onOpenMenu={() => setMenuOpen(true)}
      />

      {/* Hero — original video, editorial typography, and reservation actions. */}
      <section
        className="relative flex min-h-[88vh] flex-col overflow-hidden rounded-b-[2rem] bg-navy sm:rounded-b-[3rem]"
        aria-label="Introduction"
      >
        <video
          autoPlay
          muted
          loop
          playsInline
          preload="auto"
          className="absolute inset-0 h-full w-full object-cover"
          aria-hidden
        >
          <source src="https://res.cloudinary.com/ggcgrmaw/video/upload/v1790867012/0625-compressed.mp4" />
        </video>

        <div className="absolute inset-0 bg-navy/65" aria-hidden />

        <div className="relative z-10 mx-auto flex w-full max-w-[1400px] flex-1 flex-col justify-center px-5 pb-20 pt-32 sm:px-12 sm:pt-36 lg:px-[max(40px,8vw)] lg:pt-40">
          <div className="max-w-[850px]">
            <p
              className="flex items-center gap-3 text-xs font-semibold uppercase tracking-[0.2em] text-brand-faint"
              style={{ animation: 'hero-rise 900ms var(--ease-out-soft) both 120ms' }}
            >
              <span className="h-px w-10 bg-brand" aria-hidden />
              Smart Facility Management
            </p>

            <h1
              className="mt-6 max-w-[850px] text-[clamp(2.75rem,5.5vw,5.125rem)] font-extrabold leading-[0.98] tracking-[-0.035em] text-white"
              style={{ animation: 'hero-rise 900ms var(--ease-out-soft) both 220ms' }}
            >
              Reserve spaces. Manage resources. Simplify events.
            </h1>

            <p
              className="mt-6 max-w-[600px] text-lg leading-relaxed text-white/75 sm:text-xl"
              style={{ animation: 'hero-rise 900ms var(--ease-out-soft) both 340ms' }}
            >
              Plan and manage campus events with a centralized reservation system for facilities,
              equipment, and shared resources.
            </p>

            <div
              className="mt-9 flex flex-col gap-3 sm:flex-row sm:items-center"
              style={{ animation: 'hero-rise 900ms var(--ease-out-soft) both 460ms' }}
            >
              <Link
                to="/reserve"
                className="inline-flex h-12 items-center justify-center gap-2 rounded-full bg-brand px-8 text-sm font-semibold text-white shadow-sm transition-all duration-200 hover:bg-brand-dark hover:shadow-pop"
              >
                Create Reservation
                <ArrowRight className="size-4" aria-hidden />
              </Link>
              <a
                href="#facilities"
                className="inline-flex h-12 items-center justify-center gap-2 rounded-full border border-white/35 bg-white/10 px-8 text-sm font-semibold text-white transition-all duration-200 hover:bg-white/20"
              >
                Explore Facilities
              </a>
            </div>

            <p
              className="mt-9 flex flex-wrap items-center gap-x-7 gap-y-2.5 text-sm text-white/70"
              style={{ animation: 'hero-rise 900ms var(--ease-out-soft) both 580ms' }}
            >
              {HERO_BENEFITS.map((benefit) => (
                <span key={benefit} className="flex items-center gap-2">
                  <span className="flex size-5 items-center justify-center rounded-full bg-white/10">
                    <Check className="size-3 text-brand-faint" aria-hidden />
                  </span>
                  {benefit}
                </span>
              ))}
            </p>
          </div>
        </div>
      </section>

      {/* ===================================================================
          Value proposition — centered, spacious, editorial
          =================================================================== */}
      <section
        id="overview"
        className="scroll-mt-24 bg-white py-20 sm:py-24 lg:py-28"
      >
        <div className="mx-auto max-w-[var(--container-max-wide)] px-5 sm:px-8">
          <div
            data-overview-intro
            className="grid gap-7 border-b border-line pb-9 sm:pb-11 lg:grid-cols-12 lg:items-end lg:gap-12"
          >
            <div className="lg:col-span-7">
              <Eyebrow>Overview</Eyebrow>
              <h2
                data-overview-heading
                className="mt-5 max-w-[14ch] text-[clamp(2.25rem,4vw,3.5rem)] font-bold leading-[1.04] tracking-[-0.035em] text-navy"
              >
                Everything you need
                <br className="hidden sm:block" />
                to plan your next event.
              </h2>
            </div>
            <p className="max-w-[38ch] text-base leading-7 text-body sm:text-[17px] sm:leading-8 lg:col-span-5 lg:justify-self-end">
              GSU RESERVE brings facility reservations, shared equipment, availability, and
              event planning together in one centralized platform.
            </p>
          </div>

          <div
            data-overview-features
            className="grid gap-x-8 gap-y-8 pt-8 sm:grid-cols-2 sm:pt-10 lg:grid-cols-3 lg:gap-x-0 lg:pt-11"
          >
            {[
              {
                icon: <CalendarCheck className="size-[18px]" aria-hidden />,
                title: 'One booking flow',
                description: 'Facilities, equipment, and approvals in a single request.',
              },
              {
                icon: <Clock className="size-[18px]" aria-hidden />,
                title: 'Real-time availability',
                description: 'Live checks against schedules and inventory before you commit.',
              },
              {
                icon: <ShieldCheck className="size-[18px]" aria-hidden />,
                title: 'No requester account required',
                description:
                  'Campus and external requesters can submit a reservation request without creating an account.',
              },
            ].map((item, index) => (
              <article
                key={item.title}
                data-overview-feature
                className={cn(
                  'group relative border-t border-line pt-5 transition-transform duration-200 hover:-translate-y-0.5 sm:pt-6',
                  index > 0 && 'lg:border-l lg:pl-7',
                  index === 0 && 'lg:pr-7',
                  index === 1 && 'lg:px-7',
                  index === 2 && 'lg:pl-7',
                )}
              >
                <span
                  aria-hidden
                  className="absolute inset-x-0 -top-px h-px origin-left scale-x-0 bg-brand transition-transform duration-300 group-hover:scale-x-100"
                />
                <div className="mb-5 flex items-center gap-3 text-brand">
                  <span className="font-mono text-xs font-medium tabular-nums text-muted">
                    0{index + 1}
                  </span>
                  <span className="transition-transform duration-200 group-hover:translate-x-0.5 group-hover:-translate-y-0.5">
                    {item.icon}
                  </span>
                </div>
                <h3 className="text-[17px] font-semibold tracking-[-0.015em] text-ink">
                  {item.title}
                </h3>
                <p className="mt-2 max-w-[34ch] text-[15px] leading-7 text-body">
                  {item.description}
                </p>
              </article>
            ))}
          </div>
        </div>
      </section>

      {/* ===================================================================
          Facilities — asymmetric editorial grid
          =================================================================== */}
      <section id="facilities" className="scroll-mt-24 bg-white py-20 sm:py-24 lg:py-28">
        <div className="mx-auto max-w-[1560px] px-5 sm:px-8 xl:px-10">
          <Reveal>
            <div className="grid gap-6 border-b border-line pb-8 sm:pb-10 md:grid-cols-12 md:items-end md:gap-10">
              <div className="md:col-span-7">
                <Eyebrow>Facilities</Eyebrow>
                <h2 className="mt-4 max-w-[15ch] text-[clamp(2.1rem,3.8vw,3.5rem)] font-bold leading-[1.04] tracking-[-0.035em] text-navy">
                  Spaces made for your events.
                </h2>
              </div>
              <div className="md:col-span-5 md:justify-self-end">
                <p className="max-w-[43ch] text-base leading-7 text-body sm:text-[17px] sm:leading-8">
                  Browse available campus facilities — from auditoriums to meeting rooms —
                  each ready for your next event.
                </p>
                <Link
                  to="/facilities"
                  className="group mt-5 inline-flex items-center gap-2 text-sm font-semibold text-brand transition-colors duration-200 hover:text-brand-dark"
                >
                  View all facilities
                  <ArrowRight
                    className="size-4 transition-transform duration-300 group-hover:translate-x-0.5"
                    aria-hidden
                  />
                </Link>
              </div>
            </div>
          </Reveal>

          {facilitiesLoading ? (
            <div className="mx-auto mt-8 flex h-[350px] max-w-5xl items-center justify-center sm:h-[420px] lg:h-[480px]">
              <div className="skeleton aspect-[0.74] h-[78%] max-w-[260px] rounded-2xl sm:max-w-[300px]" aria-hidden />
            </div>
          ) : activeFacilities.length === 0 ? (
            <p className="mt-10 text-center text-sm text-muted">No facilities are published yet.</p>
          ) : selectedFacility ? (
            <div className="mt-3 sm:mt-5">
              <div className="mx-auto h-[370px] max-w-[1480px] sm:h-[440px] lg:h-[500px]">
                <DepthCarousel
                  items={facilityCarouselItems}
                  depth={220}
                  spread={90}
                  tilt={22}
                  tiltDirection="right"
                  perspective={1400}
                  visibleCards={4}
                  falloff={0.2}
                  blur={6}
                  autoplay
                  loop
                  ariaLabel="Facilities"
                  itemLabel="facility"
                  fallbackLabel="Facility photo unavailable"
                  onActiveChange={(_index, item) => {
                    if (typeof item.id === 'number') setActiveFacilityId(item.id)
                  }}
                />
              </div>

              <div className="mx-auto mt-2 max-w-5xl border-t border-line pt-5 sm:pt-6">
                <div className="flex flex-wrap items-center justify-between gap-3">
                  <div className="flex flex-wrap items-center gap-3">
                    <span
                      className={cn(
                        'inline-flex items-center gap-2 text-xs font-semibold uppercase tracking-[0.14em]',
                        selectedFacility.status === 'OPERATIONAL'
                          ? 'text-status-available'
                          : 'text-status-maintenance',
                      )}
                    >
                      <span
                        className={cn(
                          'size-2 rounded-full',
                          selectedFacility.status === 'OPERATIONAL'
                            ? 'bg-status-available'
                            : 'bg-status-maintenance',
                        )}
                        aria-hidden
                      />
                      {selectedFacility.status_label}
                    </span>
                    <span className="hidden h-4 w-px bg-line sm:block" aria-hidden />
                    <span className="text-sm font-medium text-body">
                      Maximum capacity: {selectedFacility.capacity}
                    </span>
                  </div>
                  <Link
                    to={'/facilities/' + selectedFacility.id}
                    className="group inline-flex min-h-11 items-center justify-center gap-2 bg-brand px-5 text-sm font-semibold text-white transition-colors hover:bg-brand-dark focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-brand"
                  >
                    View Facility
                    <ArrowRight
                      className="size-4 transition-transform duration-200 group-hover:translate-x-0.5"
                      aria-hidden
                    />
                  </Link>
                </div>

                <div className="mt-3 grid gap-2">
                  <h3 aria-live="polite" className="text-2xl font-bold tracking-tight text-navy sm:text-[1.75rem]">
                    {selectedFacility.name}
                  </h3>
                  {selectedFacility.description && (
                    <p className="max-w-3xl text-sm leading-6 text-body sm:text-base">
                      {selectedFacility.description}
                    </p>
                  )}
                </div>
              </div>
            </div>
          ) : null}
        </div>
      </section>

      {/* ===================================================================
          Equipment — stats + real inventory
          =================================================================== */}
      <section id="equipment" className="scroll-mt-24 bg-soft py-28 sm:py-36 lg:py-44">
        <div className="mx-auto max-w-[var(--container-max-wide)] px-5 sm:px-8">
          <Reveal>
            <div className="mx-auto max-w-3xl text-center">
              <Eyebrow centered>Equipment</Eyebrow>
              <h2 className="mt-6 text-[clamp(2.2rem,4.5vw,3.8rem)] font-bold leading-[1.06] tracking-tight text-ink">
                Everything your
                <br />
                event needs.
              </h2>
              <p className="mx-auto mt-5 max-w-xl text-lg leading-relaxed text-body">
                From AV systems to furniture — browse available equipment and reserve
                what your event requires.
              </p>
            </div>
          </Reveal>

          <Reveal delay={0.1}>
            <div className="mt-10 flex justify-center">
              <Link
                to="/equipment"
                className="group inline-flex items-center gap-2 rounded-full border border-line bg-surface px-5 py-2.5 text-sm font-semibold text-ink transition-all duration-200 hover:border-line-strong hover:shadow-card"
              >
                Browse equipment
                <ArrowRight
                  className="size-4 transition-transform duration-300 group-hover:translate-x-0.5"
                  aria-hidden
                />
              </Link>
            </div>
          </Reveal>

          {stats && (
            <Reveal delay={0.12}>
              <dl className="mx-auto mt-14 grid max-w-4xl grid-cols-2 gap-4 lg:grid-cols-4">
                {[
                  {
                    label: 'Equipment types',
                    value: stats.equipment_types,
                    color: 'text-ink',
                  },
                  {
                    label: 'Total units',
                    value: stats.total_units,
                    color: 'text-ink',
                  },
                  {
                    label: 'Available today',
                    value: stats.available_units,
                    color: 'text-status-available',
                    sub: 'units ready to reserve',
                  },
                  {
                    label: 'Reserved today',
                    value: stats.reserved_units,
                    color: 'text-status-approved',
                    sub: 'units in current reservations',
                  },
                ].map((stat) => (
                  <div
                    key={stat.label}
                    className="landing-card p-6 text-center sm:p-7"
                  >
                    <dt className="text-[11px] font-semibold uppercase tracking-[0.18em] text-muted">
                      {stat.label}
                    </dt>
                    <dd className={cn('mt-3 text-3xl font-bold tabular-nums tracking-tight sm:text-4xl', stat.color)}>
                      {stat.value}
                    </dd>
                    {stat.sub && (
                      <dd className="mt-1 text-xs text-muted">{stat.sub}</dd>
                    )}
                  </div>
                ))}
              </dl>
            </Reveal>
          )}

          {equipmentLoading && equipmentItems.length === 0 ? (
            <div className="mx-auto mt-14 flex h-[360px] max-w-5xl items-center justify-center sm:h-[430px] lg:h-[480px]">
              <div className="skeleton aspect-[1.12] w-[min(78vw,360px)] rounded-2xl" aria-hidden />
            </div>
          ) : equipmentItems.length === 0 ? (
            <p className="mt-12 text-center text-sm text-muted">
              Equipment inventory is being prepared — check back soon.
            </p>
          ) : (
            <div className="mt-8 sm:mt-10">
              <div className="mx-auto h-[330px] max-w-[1480px] sm:h-[390px] lg:h-[440px]">
                <DepthCarousel
                  items={equipmentCarouselItems}
                  depth={220}
                  spread={90}
                  tilt={22}
                  tiltDirection="right"
                  perspective={1400}
                  visibleCards={4}
                  falloff={0.2}
                  blur={6}
                  autoplay
                  loop
                  ariaLabel="Equipment"
                  itemLabel="equipment item"
                  fallbackLabel="Equipment photo unavailable"
                  cardShape="landscape"
                  imageFit="contain"
                  onActiveChange={(_index, item) => {
                    if (typeof item.id === 'number') setActiveEquipmentId(item.id)
                  }}
                />
              </div>

              <div className="mx-auto mt-3 max-w-5xl border-t border-line pt-5 sm:pt-7">
                <div className="grid gap-6 md:grid-cols-[minmax(0,1fr)_auto] md:items-start md:gap-10">
                  <div className="min-w-0">
                    <div className="flex flex-wrap items-center gap-x-3 gap-y-2">
                      <span className="text-xs font-semibold uppercase tracking-[0.16em] text-brand">
                        {selectedEquipment.category.name}
                      </span>
                      <span className="h-1 w-1 rounded-full bg-line-strong" aria-hidden />
                      <span
                        className={cn(
                          'inline-flex items-center gap-2 text-xs font-semibold uppercase tracking-[0.12em]',
                          selectedEquipment.status === 'AVAILABLE'
                            ? 'text-status-available'
                            : selectedEquipment.status === 'MAINTENANCE'
                              ? 'text-status-pending'
                              : 'text-muted',
                        )}
                      >
                        <span
                          className={cn(
                            'size-2 rounded-full',
                            selectedEquipment.status === 'AVAILABLE'
                              ? 'bg-status-available'
                              : selectedEquipment.status === 'MAINTENANCE'
                                ? 'bg-status-pending'
                                : 'bg-muted',
                          )}
                          aria-hidden
                        />
                        {selectedEquipment.status_label}
                      </span>
                    </div>
                    <h3
                      aria-live="polite"
                      className="mt-3 text-2xl font-bold tracking-tight text-navy sm:text-3xl"
                    >
                      {selectedEquipment.name}
                    </h3>
                    {selectedEquipment.description && (
                      <p className="mt-2 max-w-2xl text-sm leading-6 text-body sm:text-base">
                        {selectedEquipment.description}
                      </p>
                    )}
                    {equipmentPriceSummary(selectedEquipment) && (
                      <p className="mt-3 text-sm font-medium text-body">
                        {equipmentPriceSummary(selectedEquipment)}
                      </p>
                    )}
                  </div>

                  <Link
                    to={`/equipment/${selectedEquipment.id}`}
                    className="group inline-flex min-h-11 items-center justify-center gap-2 bg-brand px-5 text-sm font-semibold text-white transition-colors hover:bg-brand-dark focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-brand md:mt-1"
                  >
                    View Equipment
                    <ArrowRight
                      className="size-4 transition-transform duration-200 group-hover:translate-x-0.5"
                      aria-hidden
                    />
                  </Link>
                </div>

                <dl className="mt-6 grid grid-cols-2 border-y border-line sm:max-w-xl">
                  <div className="py-4 pr-4 sm:pr-8">
                    <dt className="text-[11px] font-semibold uppercase tracking-[0.14em] text-muted">
                      Available
                    </dt>
                    <dd className="mt-1.5 text-lg font-bold tabular-nums text-status-available">
                      {selectedEquipment.availability.available}{' '}
                      <span className="text-sm font-medium text-body">
                        {pluralizeUnit(selectedEquipment.unit)}
                      </span>
                    </dd>
                  </div>
                  <div className="border-l border-line py-4 pl-4 sm:pl-8">
                    <dt className="text-[11px] font-semibold uppercase tracking-[0.14em] text-muted">
                      Total inventory
                    </dt>
                    <dd className="mt-1.5 text-lg font-bold tabular-nums text-navy">
                      {selectedEquipment.total_quantity}{' '}
                      <span className="text-sm font-medium text-body">
                        {pluralizeUnit(selectedEquipment.unit)}
                      </span>
                    </dd>
                  </div>
                </dl>
              </div>
            </div>
          )}
        </div>
      </section>

      {/* ===================================================================
          How it works — clean numbered steps
          =================================================================== */}
      <section id="process" className="scroll-mt-24 bg-white py-28 sm:py-36 lg:py-44">
        <div className="mx-auto max-w-[var(--container-max)] px-5 sm:px-8">
          <Reveal>
            <div className="mx-auto max-w-3xl text-center">
              <Eyebrow centered>Process</Eyebrow>
              <h2 className="mt-6 text-[clamp(2.2rem,4.5vw,3.8rem)] font-bold leading-[1.06] tracking-tight text-ink">
                How it works.
              </h2>
              <p className="mx-auto mt-5 max-w-xl text-lg leading-relaxed text-body">
                Four steps between your idea and a confirmed event.
              </p>
            </div>
          </Reveal>

          <ol data-steps-list className="mx-auto mt-16 grid max-w-6xl md:grid-cols-4 md:gap-6">
            {STEPS.map((step) => (
              <li
                key={step.number}
                data-step
                className="group border-t border-line py-8 sm:py-10 md:py-7"
              >
                <span className="text-5xl font-semibold leading-none tracking-tight text-brand/70 tabular-nums transition-colors duration-200 group-hover:text-brand">
                  {step.number}
                </span>
                <h3 className="mt-7 text-xl font-bold tracking-tight text-ink">
                  {step.title}
                </h3>
                <p className="mt-3 max-w-[34ch] text-[15px] leading-relaxed text-body">
                  {step.description}
                </p>
              </li>
            ))}
          </ol>
        </div>
      </section>

      {/* ===================================================================
          About — editorial split
          =================================================================== */}
      <section id="about" className="scroll-mt-24 bg-soft py-28 sm:py-36 lg:py-44">
        <div className="mx-auto grid max-w-[var(--container-max)] gap-12 px-5 sm:px-8 lg:grid-cols-12 lg:gap-16">
          <div className="lg:col-span-4">
            <Reveal>
              <Eyebrow>About</Eyebrow>
            </Reveal>
          </div>
          <div className="max-w-3xl lg:col-span-8">
            <StaggeredHeading
              lines={['GSU RESERVE, in brief.']}
              className="text-[clamp(2rem,3.6vw,3rem)] leading-[1.1]"
            />
            <Reveal delay={0.1}>
              <p className="mt-7 text-lg leading-relaxed text-body">
                GSU RESERVE is a Smart Facility &amp; Resource Reservation System designed to
                simplify campus event planning and centralized management of facilities and shared
                resources. Facilities are physical spaces; resources are the equipment your event
                depends on. Public requesters can submit a reservation without creating an account;
                GSU staff use accounts to review and manage requests.
              </p>
            </Reveal>
            <Reveal delay={0.18}>
              <div className="mt-8 grid gap-4 sm:grid-cols-3">
                {[
                  { icon: <Building2 className="size-5" aria-hidden />, label: 'Facility management' },
                  { icon: <Package className="size-5" aria-hidden />, label: 'Resource tracking' },
                  { icon: <CalendarDays className="size-5" aria-hidden />, label: 'Event scheduling' },
                ].map((item) => (
                  <div key={item.label} className="flex items-center gap-3 rounded-xl border border-line bg-surface px-4 py-3">
                    <span className="flex size-9 shrink-0 items-center justify-center rounded-lg bg-brand-soft text-brand">
                      {item.icon}
                    </span>
                    <span className="text-sm font-medium text-ink">{item.label}</span>
                  </div>
                ))}
              </div>
            </Reveal>
            <Reveal delay={0.24}>
              <Link
                to="/about"
                className="group mt-8 inline-flex items-center gap-2 text-sm font-semibold text-brand transition-colors hover:text-brand-dark"
              >
                More about GSU RESERVE
                <ArrowRight
                  className="size-4 transition-transform duration-300 group-hover:translate-x-0.5"
                  aria-hidden
                />
              </Link>
            </Reveal>
          </div>
        </div>
      </section>

      {/* ===================================================================
          Final CTA — dark cinematic
          =================================================================== */}
      <section className="overflow-hidden bg-navy py-28 sm:py-36 lg:py-44">
        <div className="mx-auto max-w-3xl px-5 text-center">
          <Reveal>
            <Eyebrow onDark centered>
              Get started
            </Eyebrow>
            <h2 className="mt-6 text-[clamp(2.2rem,5vw,3.6rem)] font-bold leading-[1.06] tracking-tight text-white">
              Ready to plan your next event?
            </h2>
            <p className="mx-auto mt-5 max-w-xl text-lg leading-relaxed text-white/70">
              Choose an organization type, select a facility, and submit your request for GSU review.
            </p>
            <div className="mt-10 flex flex-col items-center justify-center gap-3 sm:flex-row">
              <Link
                to="/reserve"
                className="inline-flex h-12 w-full items-center justify-center gap-2 rounded-full bg-brand px-8 text-[15px] font-semibold text-white shadow-sm transition-all duration-200 hover:bg-brand-dark hover:shadow-pop sm:w-auto"
              >
                Create Reservation
                <ArrowRight className="size-4" aria-hidden />
              </Link>
              <Link
                to="/login"
                className="inline-flex h-12 w-full items-center justify-center rounded-full border border-white/25 px-8 text-[15px] font-semibold text-white transition-all duration-200 hover:bg-white/10 sm:w-auto"
              >
                Staff/Admin Login
              </Link>
            </div>
            <p className="mt-7 flex items-center justify-center gap-1.5 text-xs text-white/50">
              <ShieldCheck className="size-3.5 text-brand-faint" aria-hidden />
              Internal and external organizations reserve through this same interface.
            </p>
          </Reveal>
        </div>
      </section>

      {/* ===================================================================
          Footer — premium minimal
          =================================================================== */}
      <footer className="border-t border-line bg-white" aria-label="Site footer">
        <div className="mx-auto max-w-[var(--container-max-wide)] px-5 py-16 sm:px-8 sm:py-20">
          <div className="grid gap-12 md:grid-cols-12 md:gap-8">
            <div className="md:col-span-5">
              <BrandMark />
              <p className="mt-5 max-w-sm text-sm leading-relaxed text-body">
                Smart Facility &amp; Resource Reservation System — centralized reservations for
                campus facilities, equipment, and shared resources.
              </p>
              <div className="mt-6 flex items-center gap-1.5 text-xs text-muted">
                <ShieldCheck className="size-3.5 text-status-available" aria-hidden />
                One reservation system for campus and external organizations
              </div>
            </div>

            <div className="md:col-span-3">
              <p className="text-[11px] font-semibold uppercase tracking-[0.2em] text-muted">
                Explore
              </p>
              <ul className="mt-5 space-y-3 text-sm">
                <li>
                  <a href="#overview" className="text-body transition-colors hover:text-ink">
                    Overview
                  </a>
                </li>
                <li>
                  <a href="#facilities" className="text-body transition-colors hover:text-ink">
                    Facilities
                  </a>
                </li>
                <li>
                  <a href="#equipment" className="text-body transition-colors hover:text-ink">
                    Equipment
                  </a>
                </li>
                <li>
                  <Link to="/about" className="text-body transition-colors hover:text-ink">
                    About Us
                  </Link>
                </li>
              </ul>
            </div>

            <div className="md:col-span-4">
              <p className="text-[11px] font-semibold uppercase tracking-[0.2em] text-muted">
                Account
              </p>
              <ul className="mt-5 space-y-3 text-sm">
                <li>
                  <Link to="/login" className="text-body transition-colors hover:text-ink">
                    Staff/Admin Login
                  </Link>
                </li>
                <li>
                  <Link to="/reserve" className="text-body transition-colors hover:text-ink">
                    Create Reservation
                  </Link>
                </li>
              </ul>
            </div>
          </div>

          <div className="mt-14 flex flex-wrap items-center justify-between gap-3 border-t border-line pt-8 text-xs text-muted">
            <p>&copy; {new Date().getFullYear()} GSU RESERVE. Managed by the GSU Office.</p>
            <p className="flex items-center gap-1.5">
              <LayoutDashboard className="size-3.5" aria-hidden />
              Built for campus event management
            </p>
          </div>
        </div>
      </footer>

      <MobileMenu open={menuOpen} onClose={closeMenu} />

      {/* Public assistant — public knowledge only until the visitor signs in. */}
      <ChatWidget />
    </div>
  )
}
