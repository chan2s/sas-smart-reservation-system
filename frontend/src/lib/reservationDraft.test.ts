import { beforeEach, describe, expect, it } from 'vitest'
import {
  clampItemsToAvailability,
  clearDraft,
  emptyDraft,
  loadDraft,
  publicRequesterValidationErrors,
  saveDraft,
  type PublicRequesterDraft,
} from './reservationDraft'

describe('schedule-specific equipment selections', () => {
  it('clamps or removes selections when refreshed inventory is lower', () => {
    expect(
      clampItemsToAvailability(
        { 10: 3, 11: 1, 12: 2 },
        { 10: 2, 11: 0 },
      ),
    ).toEqual({ 10: 2 })
  })
})

describe('public organization persistence', () => {
  beforeEach(() => clearDraft(true))

  it('restores the selected Internal organization after a refresh mid-wizard', () => {
    const publicRequester: PublicRequesterDraft = {
      requesterType: 'CAMPUS',
      internalOrganizationId: '27',
      external: {
        organization: 'College of Arts and Sciences',
        organization_type: 'SCHOOL',
        contact_person: '',
        contact_email: 'representative@example.com',
      },
    }
    saveDraft({ ...emptyDraft(), publicRequester }, true)
    expect(loadDraft(true)?.publicRequester).toEqual(publicRequester)
  })

  it('normalizes a public organization block saved by an older build', () => {
    saveDraft(
      {
        ...emptyDraft(),
        publicRequester: { requesterType: 'EXTERNAL' } as unknown as PublicRequesterDraft,
      },
      true,
    )
    expect(loadDraft(true)?.publicRequester).toEqual({
      requesterType: 'EXTERNAL',
      internalOrganizationId: '',
      external: {
        organization: '',
        organization_type: 'SCHOOL',
        contact_person: '',
        contact_email: '',
      },
    })
  })
})

describe('public requester validation', () => {
  it('allows a valid Internal profile without requiring External-only fields', () => {
    expect(
      publicRequesterValidationErrors({
        requesterType: 'CAMPUS',
        organizationId: '27',
        organizationName: '',
        organizationType: '',
        contactEmail: 'representative@example.com',
      }),
    ).toEqual([])
  })

  it('explains each missing Internal requirement without blocking on optional fields', () => {
    expect(
      publicRequesterValidationErrors({
        requesterType: 'CAMPUS',
        organizationId: '',
        organizationName: '',
        organizationType: '',
        contactEmail: 'invalid-email',
      }),
    ).toEqual([
      'Select your college, office, or unit.',
      'Enter a valid contact email.',
    ])
  })

  it('keeps the existing External organization requirements', () => {
    expect(
      publicRequesterValidationErrors({
        requesterType: 'EXTERNAL',
        organizationId: '',
        organizationName: '',
        organizationType: '',
        contactEmail: '',
      }),
    ).toEqual([
      'Enter an external organization name.',
      'Select an external organization type.',
      'Enter a valid contact email.',
    ])
  })
})
