declare module "lucide-react" {
  import type { ComponentType, SVGProps } from "react"

  export type LucideIcon = ComponentType<
    SVGProps<SVGSVGElement> & {
      size?: number | string
      strokeWidth?: number | string
      absoluteStrokeWidth?: boolean
    }
  >

  export const ArrowDown: LucideIcon
  export const ArrowUp: LucideIcon
  export const Bug: LucideIcon
  export const Check: LucideIcon
  export const ChevronDown: LucideIcon
  export const ChevronRight: LucideIcon
  export const Circle: LucideIcon
  export const Copy: LucideIcon
  export const CornerDownLeft: LucideIcon
  export const Cpu: LucideIcon
  export const FileText: LucideIcon
  export const Folder: LucideIcon
  export const FolderOpen: LucideIcon
  export const FolderSearch: LucideIcon
  export const Gauge: LucideIcon
  export const Globe: LucideIcon
  export const LoaderCircle: LucideIcon
  export const Minus: LucideIcon
  export const PanelLeft: LucideIcon
  export const PanelRight: LucideIcon
  export const PencilLine: LucideIcon
  export const Plus: LucideIcon
  export const RefreshCw: LucideIcon
  export const Rocket: LucideIcon
  export const Search: LucideIcon
  export const ShieldAlert: LucideIcon
  export const Sparkles: LucideIcon
  export const Square: LucideIcon
  export const SquareTerminal: LucideIcon
  export const TerminalSquare: LucideIcon
  export const Users: LucideIcon
  export const Wrench: LucideIcon
  export const X: LucideIcon
}
