import { afterEach, describe, expect, it } from 'vitest'
import {
  equipmentPrimaryImageUrl,
  facilityPrimaryImageUrl,
  getEquipmentImageUrl,
} from './utils'

describe('uploaded image URLs', () => {
  afterEach(() => {
    window.history.replaceState(null, '', '/')
  })

  it('loads absolute backend media URLs through the public frontend origin', () => {
    expect(getEquipmentImageUrl('http://backend:8000/media/equipment/led-wall.webp'))
      .toBe('/media/equipment/led-wall.webp')
  })

  it('preserves query strings and repairs malformed API media paths', () => {
    expect(getEquipmentImageUrl('/api/equipment/media/equipment/sound-system.jpg?version=2'))
      .toBe('/media/equipment/sound-system.jpg?version=2')
  })

  it('keeps local previews and non-media CDN URLs intact', () => {
    expect(getEquipmentImageUrl('blob:https://example.test/preview')).toBe(
      'blob:https://example.test/preview',
    )
    expect(getEquipmentImageUrl('https://cdn.example.test/photos/item.webp')).toBe(
      'https://cdn.example.test/photos/item.webp',
    )
  })

  it('uses the configured primary gallery image for each public record', () => {
    expect(facilityPrimaryImageUrl({
      image: null,
      images: [{ id: 1, url: 'http://backend:8000/media/facilities/cafeteria.jpg', is_primary: true, order: 0 }],
    })).toBe('/media/facilities/cafeteria.jpg')

    expect(equipmentPrimaryImageUrl({
      image: null,
      images: [{ id: 2, url: 'http://backend:8000/media/equipment/led-wall.webp', caption: '', display_order: 0, is_primary: true }],
    })).toBe('/media/equipment/led-wall.webp')

    expect(facilityPrimaryImageUrl({ image: null, images: [] })).toBeNull()
    expect(equipmentPrimaryImageUrl({ image: null, images: [] })).toBeNull()
  })
})
