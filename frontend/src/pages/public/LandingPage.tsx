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
  Users,
} from 'lucide-react'
import { useEquipment, useEquipmentStats, useFacilities } from '@/hooks/queries'
import { equipmentPrimaryImageUrl, facilityPrimaryImageUrl, cn, pluralizeUnit } from '@/lib/utils'
import { BrandMark } from '@/components/auth/AuthPanel'
import { ChatWidget } from '@/components/chatbot/ChatWidget'
import { LandingNav, MobileMenu } from '@/components/landing/LandingNav'
import { Eyebrow, Reveal, prefersReducedMotion } from '@/components/landing/LandingMotion'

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
  const { data: equipment } = useEquipment()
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
  const featured = activeFacilities[0]
  const secondary = activeFacilities.slice(1, 3)

  const equipmentItems = (equipment ?? []).filter((item) => item.is_active).slice(0, 8)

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
      const introVisual = root.querySelector<HTMLElement>('[data-intro-visual]')
      if (introVisual) {
        gsap.fromTo(
          introVisual,
          { y: 40 },
          {
            y: -24,
            ease: 'none',
            scrollTrigger: {
              trigger: '[data-intro-section]',
              start: 'top bottom',
              end: 'bottom top',
              scrub: true,
            },
          },
        )
      }

      const featuredMedia = root.querySelector<HTMLElement>('[data-facility-featured-media]')
      if (featuredMedia) {
        gsap.fromTo(
          featuredMedia,
          { yPercent: -8 },
          {
            yPercent: 8,
            ease: 'none',
            scrollTrigger: {
              trigger: '[data-facility-featured]',
              start: 'top bottom',
              end: 'bottom top',
              scrub: true,
            },
          },
        )
      }

      root.querySelectorAll<HTMLElement>('[data-facility-side-media]').forEach((media) => {
        gsap.fromTo(
          media,
          { yPercent: 6 },
          {
            yPercent: -6,
            ease: 'none',
            scrollTrigger: {
              trigger: media,
              start: 'top bottom',
              end: 'bottom top',
              scrub: true,
            },
          },
        )
      })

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

      root.querySelectorAll<HTMLElement>('[data-equipment-media]').forEach((media) => {
        gsap.fromTo(
          media,
          { yPercent: -5 },
          {
            yPercent: 5,
            ease: 'none',
            scrollTrigger: {
              trigger: media,
              start: 'top bottom',
              end: 'bottom top',
              scrub: true,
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
        data-intro-section
        className="scroll-mt-24 bg-white py-28 sm:py-36 lg:py-44"
      >
        <div className="mx-auto max-w-[var(--container-max)] px-5 sm:px-8">
          <div className="mx-auto max-w-3xl text-center">
            <Reveal>
              <Eyebrow centered>Overview</Eyebrow>
            </Reveal>
            <Reveal delay={0.08}>
              <h2 className="mt-6 text-[clamp(2.2rem,4.5vw,3.8rem)] font-bold leading-[1.06] tracking-tight text-ink">
                Everything you need
                <br />
                to plan your next event.
              </h2>
            </Reveal>
            <Reveal delay={0.16}>
              <p className="mx-auto mt-6 max-w-xl text-lg leading-relaxed text-body">
                GSU RESERVE brings facility reservations, shared equipment, availability, and
                event planning together in one centralized platform.
              </p>
            </Reveal>
          </div>

          {/* Feature highlights — three-column cards */}
          <div
            data-intro-visual
            className="mx-auto mt-16 grid max-w-5xl gap-5 sm:grid-cols-3"
          >
            {[
              {
                icon: <CalendarCheck className="size-5" aria-hidden />,
                title: 'One booking flow',
                description:
                  'Facilities, equipment, and approvals in a single request.',
              },
              {
                icon: <Clock className="size-5" aria-hidden />,
                title: 'Real-time availability',
                description:
                  'Live checks against schedules and inventory before you commit.',
              },
              {
                icon: <ShieldCheck className="size-5" aria-hidden />,
                title: 'No requester account required',
                description:
                  'Campus and external requesters can submit a reservation request without signing in.',
              },
            ].map((item) => (
              <Reveal key={item.title} delay={0.1}>
                <div className="landing-card group p-7 sm:p-8">
                  <span className="flex size-11 items-center justify-center rounded-2xl bg-brand-soft text-brand transition-colors duration-200 group-hover:bg-brand group-hover:text-white">
                    {item.icon}
                  </span>
                  <h3 className="mt-5 text-[15px] font-semibold tracking-tight text-ink">
                    {item.title}
                  </h3>
                  <p className="mt-2 text-sm leading-relaxed text-body">
                    {item.description}
                  </p>
                </div>
              </Reveal>
            ))}
          </div>
        </div>
      </section>

      {/* ===================================================================
          Facilities — asymmetric editorial grid
          =================================================================== */}
      <section id="facilities" className="scroll-mt-24 bg-white py-28 sm:py-36 lg:py-44">
        <div className="mx-auto max-w-[var(--container-max-wide)] px-5 sm:px-8">
          <Reveal>
            <div className="mx-auto max-w-3xl text-center">
              <Eyebrow centered>Facilities</Eyebrow>
              <h2 className="mt-6 text-[clamp(2.2rem,4.5vw,3.8rem)] font-bold leading-[1.06] tracking-tight text-ink">
                Spaces made
                <br />
                for your events.
              </h2>
              <p className="mx-auto mt-5 max-w-xl text-lg leading-relaxed text-body">
                Browse available campus facilities — from auditoriums to meeting rooms —
                each ready for your next event.
              </p>
            </div>
          </Reveal>

          <Reveal delay={0.1}>
            <div className="mt-10 flex justify-center">
              <Link
                to="/facilities"
                className="group inline-flex items-center gap-2 rounded-full border border-line bg-soft px-5 py-2.5 text-sm font-semibold text-ink transition-all duration-200 hover:border-line-strong hover:bg-surface hover:shadow-card"
              >
                View all facilities
                <ArrowRight
                  className="size-4 transition-transform duration-300 group-hover:translate-x-0.5"
                  aria-hidden
                />
              </Link>
            </div>
          </Reveal>

          {facilitiesLoading ? (
            <div className="mt-14 grid gap-5 lg:grid-cols-12">
              <div className="skeleton aspect-[16/10] rounded-[2rem] lg:col-span-8" aria-hidden />
              <div className="grid content-start gap-5 lg:col-span-4">
                <div className="skeleton aspect-[16/9] rounded-2xl" aria-hidden />
                <div className="skeleton aspect-[16/9] rounded-2xl" aria-hidden />
              </div>
            </div>
          ) : activeFacilities.length === 0 ? (
            <p className="mt-14 text-center text-sm text-muted">No facilities are published yet.</p>
          ) : (
            <div className="mt-14 grid gap-5 lg:grid-cols-12">
              {featured && (
                <div data-facility-featured className="lg:col-span-8">
                  <Link to={`/facilities/${featured.id}`} className="group block">
                    <article className="relative aspect-[16/10] overflow-hidden rounded-[2rem] sm:aspect-[16/9]">
                      <div
                        data-facility-featured-media
                        data-clip-reveal
                        className="absolute inset-0 scale-[1.18]"
                      >
                        {facilityPrimaryImageUrl(featured) ? (
                          <img
                            src={facilityPrimaryImageUrl(featured) ?? undefined}
                            alt={`${featured.name} facility`}
                            className="h-full w-full object-cover"
                            loading="lazy"
                          />
                        ) : (
                          <div className="flex h-full items-center justify-center bg-navy-2 text-white/40">
                            <Building2 className="size-14" aria-hidden />
                          </div>
                        )}
                      </div>
                      <div
                        className="absolute inset-0 bg-navy/45"
                        aria-hidden
                      />
                      <div className="absolute inset-x-0 bottom-0 flex flex-wrap items-end justify-between gap-3 p-6 sm:p-8">
                        <div>
                          <p className="mb-2 text-xs font-semibold uppercase tracking-[0.18em] text-white/75">
                            {featured.status_label} <span aria-hidden>·</span> {featured.capacity} capacity
                          </p>
                          <h3 className="text-2xl font-bold tracking-tight text-white sm:text-3xl">
                            {featured.name}
                          </h3>
                          <p className="mt-1.5 line-clamp-2 max-w-lg text-sm leading-relaxed text-white/75">
                            {featured.description}
                          </p>
                        </div>
                        <span className="inline-flex items-center gap-1.5 rounded-full bg-white/15 px-4 py-2 text-sm font-semibold text-white backdrop-blur-sm transition-colors duration-200 group-hover:bg-white/25">
                          View facility
                          <ArrowRight
                            className="size-4 transition-transform duration-300 group-hover:translate-x-0.5"
                            aria-hidden
                          />
                        </span>
                      </div>
                    </article>
                  </Link>
                </div>
              )}

              <div className="grid content-start gap-5 lg:col-span-4">
                {secondary.map((facility) => {
                  const operational = facility.status === 'OPERATIONAL'
                  return (
                    <Link
                      key={facility.id}
                      to={`/facilities/${facility.id}`}
                      className="group block"
                    >
                      <article className="relative aspect-[16/9] overflow-hidden rounded-2xl border border-line bg-soft transition-all duration-300 hover:border-line-strong hover:shadow-card">
                        <div
                          data-facility-side-media
                          data-clip-reveal
                          className="absolute inset-0 scale-[1.12]"
                        >
                          {facilityPrimaryImageUrl(facility) ? (
                            <img
                              src={facilityPrimaryImageUrl(facility) ?? undefined}
                              alt=""
                              className="h-full w-full object-cover"
                              loading="lazy"
                            />
                          ) : (
                            <div className="flex h-full items-center justify-center bg-navy-2 text-white/40">
                              <Building2 className="size-10" aria-hidden />
                            </div>
                          )}
                        </div>
                        <div
                          className="absolute inset-0 bg-navy/45"
                          aria-hidden
                        />
                        <span
                          className={cn(
                            'absolute left-4 top-4 inline-flex items-center gap-1.5 rounded-full px-3 py-1 text-xs font-semibold backdrop-blur-md',
                            operational
                              ? 'bg-white/90 text-status-available'
                              : 'bg-white/90 text-status-maintenance',
                          )}
                        >
                          <span
                            className={cn(
                              'size-1.5 rounded-full',
                              operational ? 'bg-status-available' : 'bg-status-maintenance',
                            )}
                            aria-hidden
                          />
                          {facility.status_label}
                        </span>
                        <div className="absolute inset-x-0 bottom-0 p-5 sm:p-6">
                          <h3 className="text-xl font-bold tracking-tight text-white">
                            {facility.name}
                          </h3>
                          <p className="mt-1 flex items-center gap-1.5 text-sm text-white/70">
                            <Users className="size-4" aria-hidden />
                            {facility.capacity} capacity
                          </p>
                          {facility.description && (
                            <p className="mt-2 line-clamp-2 text-sm leading-relaxed text-white/75">
                              {facility.description}
                            </p>
                          )}
                        </div>
                      </article>
                    </Link>
                  )
                })}
              </div>
            </div>
          )}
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

          {equipmentItems.length === 0 ? (
            <p className="mt-12 text-center text-sm text-muted">
              Equipment inventory is being prepared — check back soon.
            </p>
          ) : (
            <ul className="mx-auto mt-14 grid max-w-6xl gap-x-6 gap-y-10 sm:grid-cols-2 lg:grid-cols-4">
              {equipmentItems.map((item) => (
                <li key={item.id} data-equipment-card>
                  <Link
                    to={`/equipment/${item.id}`}
                    className="group flex h-full flex-col"
                  >
                    <div className="relative aspect-[4/3] overflow-hidden bg-navy-2">
                      {equipmentPrimaryImageUrl(item) ? (
                        <img
                          data-equipment-media
                          src={equipmentPrimaryImageUrl(item) ?? undefined}
                          alt={item.name}
                          className="absolute inset-0 h-[115%] w-full object-cover transition-transform duration-500 group-hover:scale-[1.04]"
                          loading="lazy"
                        />
                      ) : (
                        <div className="absolute inset-0 flex items-end bg-navy-2 p-5 text-white/70">
                          <span className="text-xs font-semibold uppercase tracking-[0.18em]">
                            {item.category.name}
                          </span>
                        </div>
                      )}
                    </div>
                    <div className="flex flex-1 flex-col border-b border-line py-5">
                      <p className="text-[11px] font-semibold uppercase tracking-[0.18em] text-brand">
                        {item.category.name}
                      </p>
                      <h3 className="mt-2 text-lg font-semibold tracking-tight text-ink transition-colors group-hover:text-brand">
                        {item.name}
                      </h3>
                      <p className="mt-2 line-clamp-2 text-sm leading-relaxed text-body">
                        {item.description || 'Available as part of the campus reservation inventory.'}
                      </p>
                      <div className="mt-auto flex flex-wrap items-baseline justify-between gap-x-3 gap-y-1 pt-5 text-sm">
                        <span className="font-semibold text-status-available">
                          {item.availability.available} {pluralizeUnit(item.unit)} available
                        </span>
                        <span className="text-muted">
                          {item.total_quantity} {pluralizeUnit(item.unit)} total
                        </span>
                      </div>
                    </div>
                  </Link>
                </li>
              ))}
            </ul>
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
