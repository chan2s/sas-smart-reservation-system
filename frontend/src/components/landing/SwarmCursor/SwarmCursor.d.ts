import type { CSSProperties, HTMLAttributes, ReactElement, ReactNode } from 'react'

export interface SwarmCursorProps extends HTMLAttributes<HTMLDivElement> {
  count?: number
  size?: number
  shape?: 'dot' | 'square' | 'streak'
  color?: string
  accentColor?: string
  spread?: number
  speed?: number
  swirl?: number
  tail?: number
  trail?: number
  wander?: number
  depth?: number
  targets?: string
  idle?: 'roam' | 'gather' | 'hide'
  clickEffect?: 'burst' | 'pulse' | 'none'
  hideCursor?: boolean
  intro?: boolean
  enabled?: boolean
  lightMode?: boolean
  dpr?: number
  children?: ReactNode
  className?: string
  style?: CSSProperties
}

declare function SwarmCursor(props: SwarmCursorProps): ReactElement

export default SwarmCursor
