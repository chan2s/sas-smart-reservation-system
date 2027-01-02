import { afterEach, describe, expect, it } from 'vitest'
import {
  applyPesoInputChange,
  equipmentPrimaryImageUrl,
  facilityPrimaryImageUrl,
  formatPesoInput,
  getEquipmentImageUrl,
  padPesoInput,
  toPesoInputValue,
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

describe('peso input formatting', () => {
  it('formats raw amounts with commas and two decimals', () => {
    expect(formatPesoInput('100')).toBe('100.00')
    expect(formatPesoInput('1000')).toBe('1,000.00')
    expect(formatPesoInput('12500')).toBe('12,500.00')
    expect(formatPesoInput('25450')).toBe('25,450.00')
    expect(formatPesoInput('125000')).toBe('125,000.00')
    expect(formatPesoInput('1250000')).toBe('1,250,000.00')
    expect(formatPesoInput('25450.75')).toBe('25,450.75')
    expect(formatPesoInput('')).toBe('')
  })

  it('accepts pasted values with or without commas', () => {
    const pasted = applyPesoInputChange('25,450.75', '', '', 9)
    expect(pasted.raw).toBe('25450.75')
    expect(formatPesoInput(pasted.raw)).toBe('25,450.75')
  })

  it('keeps the caret in place when typing and inserting commas', () => {
    const typed = applyPesoInputChange('25450.00', '2,545.00', '2545', 6)
    expect(typed.raw).toBe('25450')
    expect(formatPesoInput(typed.raw)).toBe('25,450.00')
    expect(typed.caret).toBe(6)

    const middle = applyPesoInputChange('259,450.00', '25,450.00', '25450', 3)
    expect(middle.raw).toBe('259450')
    expect(formatPesoInput(middle.raw)).toBe('259,450.00')
    expect(middle.caret).toBe(4)
  })

  it('handles deleting digits and decimal input', () => {
    const deleted = applyPesoInputChange('2,450.00', '25,450.00', '25450', 1)
    expect(deleted.raw).toBe('2450')
    expect(formatPesoInput(deleted.raw)).toBe('2,450.00')
    expect(deleted.caret).toBe(2)

    const dot = applyPesoInputChange('25,450..00', '25,450.00', '25450', 7)
    expect(formatPesoInput(dot.raw)).toBe('25,450.')
    expect(dot.caret).toBe(7)

    const decimal = applyPesoInputChange('25,450.75', '25,450.7', '25450.7', 8)
    expect(decimal.raw).toBe('25450.75')
    expect(formatPesoInput(decimal.raw)).toBe('25,450.75')
  })

  it('adds digits typed after the automatic decimals to the integer part', () => {
    const result = applyPesoInputChange('1,000.005', '1,000.00', '1000', 9)
    expect(result.raw).toBe('10005')
    expect(formatPesoInput(result.raw)).toBe('10,005.00')
  })

  it('drops invalid characters and pads decimals on blur', () => {
    const invalid = applyPesoInputChange('12a3x', '', '', 5)
    expect(invalid.raw).toBe('123')
    expect(padPesoInput('25450.7')).toBe('25450.70')
    expect(padPesoInput('25450')).toBe('25450')
    expect(toPesoInputValue('5000.00')).toBe('5000')
    expect(toPesoInputValue('5000.75')).toBe('5000.75')
  })
})
