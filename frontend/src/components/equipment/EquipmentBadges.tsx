import { Badge } from '@/components/ui/Badge'
import type { Equipment, EquipmentCondition } from '@/lib/types'

export function EquipmentStatusBadge({
  item,
}: {
  item: Pick<Equipment, 'is_active' | 'status' | 'availability' | 'total_quantity'>
}) {
  if (!item.is_active) return <Badge tone="gray">Archived</Badge>
  
  // Use the availability status from the backend which now provides
  // more meaningful labels: AVAILABLE, PARTIALLY_AVAILABLE, RESERVED,
  // UNDER_MAINTENANCE, UNAVAILABLE, RETIRED
  switch (item.availability.status) {
    case 'AVAILABLE':
      return <Badge tone="emerald">Available</Badge>
    case 'PARTIALLY_AVAILABLE':
      return <Badge tone="sky">Partially Available</Badge>
    case 'RESERVED':
      return <Badge tone="brand">Reserved</Badge>
    case 'UNDER_MAINTENANCE':
      return <Badge tone="orange">Under Maintenance</Badge>
    case 'UNAVAILABLE':
      return <Badge tone="rose">Unavailable</Badge>
    case 'RETIRED':
      return <Badge tone="gray">Retired</Badge>
    default:
      // Fallback for backward compatibility with old status values
      if (item.availability.available === 0) {
        return <Badge tone="rose">Unavailable</Badge>
      }
      if (item.availability.available < item.total_quantity) {
        return <Badge tone="sky">Partially Available</Badge>
      }
      return <Badge tone="emerald">Available</Badge>
  }
}

export function ConditionBadge({ condition }: { condition: EquipmentCondition }) {
  if (condition === 'EXCELLENT' || condition === 'GOOD')
    return <Badge tone="emerald">{condition === 'EXCELLENT' ? 'Excellent' : 'Good'}</Badge>
  if (condition === 'FAIR') return <Badge tone="amber">Fair</Badge>
  return <Badge tone="rose">{condition === 'POOR' ? 'Poor' : 'Damaged'}</Badge>
}
