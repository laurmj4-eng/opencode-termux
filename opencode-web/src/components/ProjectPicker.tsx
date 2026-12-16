import { useEffect, useRef, useState } from "react"
import type { KeyboardEvent } from "react"
import type { ReactElement } from "react"
import {
  Check,
  ChevronDown,
  ChevronRight,
  CornerDownLeft,
  Folder,
  FolderOpen,
  RefreshCw,
} from "lucide-react"
import "./ProjectPicker.css"

export interface ProjectEntry {
  id: string
  worktree: string
  vcs?: string
  name?: string
}

export interface ProjectPickerProps {
  projects: ProjectEntry[]
  directory: string | null
  busy?: boolean
  onPick: (directory: string) => void
  onOpenFolder: (path: string) => void
  onRefresh: () => void
}

const ABSOLUTE_PATH = /^(?:[A-Za-z]:[\\/]|\\\\|\/)/

function splitPath(path: string): { base: string; parent: string } {
  const cleaned = path.replace(/[\\/]+$/, "")
  const idx = Math.max(cleaned.lastIndexOf("\\"), cleaned.lastIndexOf("/"))
  if (idx < 0) return { base: path, parent: "" }
  return { base: cleaned.slice(idx + 1), parent: cleaned.slice(0, idx) }
}

function isAbsolute(path: string): boolean {
  return ABSOLUTE_PATH.test(path)
}

export function ProjectPicker(props: ProjectPickerProps): ReactElement {
  const { projects, directory, busy = false, onPick, onOpenFolder, onRefresh } = props
  const [expanded, setExpanded] = useState(true)
  const [openFolder, setOpenFolder] = useState(false)
  const [folderPath, setFolderPath] = useState(directory ?? "")
  const [folderError, setFolderError] = useState<string | null>(null)
  const folderInputRef = useRef<HTMLInputElement>(null)

  useEffect(() => {
    setFolderPath(directory ?? "")
    setFolderError(null)
  }, [directory])

  useEffect(() => {
    if (!openFolder) return
    const el = folderInputRef.current
    if (el) {
      el.focus()
      el.select()
    }
  }, [openFolder])

  const closeOpenFolder = () => {
    setOpenFolder(false)
    setFolderError(null)
    setFolderPath(directory ?? "")
  }

  const confirmOpenFolder = () => {
    const trimmed = folderPath.trim()
    if (!isAbsolute(trimmed)) {
      setFolderError("Absolute path required")
      return
    }
    setFolderError(null)
    onOpenFolder(trimmed)
  }

  const onFolderKeyDown = (event: KeyboardEvent<HTMLInputElement>) => {
    if (event.key === "Enter") {
      event.preventDefault()
      confirmOpenFolder()
    } else if (event.key === "Escape") {
      event.preventDefault()
      closeOpenFolder()
    }
  }

  const current = directory ? splitPath(directory) : null

  return (
    <div className="pp-root">
      <div className="pp-header">
        <Folder size={13} strokeWidth={1.7} aria-hidden="true" />
        <span className="pp-header-label">PROJECTS</span>
        <button
          type="button"
          className="pp-icon-btn"
          aria-label="Refresh projects"
          title="Refresh projects"
          disabled={busy}
          onClick={onRefresh}
        >
          <RefreshCw size={12} strokeWidth={1.8} className={busy ? "pp-spin" : undefined} />
        </button>
        <button
          type="button"
          className="pp-icon-btn"
          aria-label={expanded ? "Collapse projects" : "Expand projects"}
          aria-expanded={expanded}
          title={expanded ? "Collapse" : "Expand"}
          onClick={() => setExpanded((v) => !v)}
        >
          {expanded ? (
            <ChevronDown size={12} strokeWidth={1.8} />
          ) : (
            <ChevronRight size={12} strokeWidth={1.8} />
          )}
        </button>
      </div>

      <div className="pp-summary" title={directory ?? "no project"}>
        <FolderOpen size={12} strokeWidth={1.7} aria-hidden="true" />
        <span className="pp-summary-text">{current ? current.base : "no project"}</span>
      </div>

      {expanded ? (
        <div className="pp-list" role="listbox" aria-label="Projects">
          {projects.length === 0 ? (
            <div className="pp-empty">__No projects registered__</div>
          ) : (
            projects.map((project) => {
              const { base } = splitPath(project.worktree)
              const selected =
                directory !== null &&
                project.worktree.localeCompare(directory, undefined, { sensitivity: "accent" }) === 0
              return (
                <button
                  key={project.id}
                  type="button"
                  role="option"
                  aria-selected={selected}
                  className="pp-row"
                  title={project.worktree}
                  onClick={() => onPick(project.worktree)}
                >
                  <span className="pp-row-main">
                    <span className="pp-row-name">{project.name ?? base}</span>
                    {project.vcs === "git" ? <span className="pp-badge">git</span> : null}
                    {selected ? (
                      <Check size={12} strokeWidth={2} className="pp-row-check" aria-hidden="true" />
                    ) : null}
                  </span>
                  <span className="pp-row-parent">{project.worktree}</span>
                </button>
              )
            })
          )}

          <div className="pp-open-folder">
            {openFolder ? (
              <div className="pp-open-folder-row">
                <input
                  ref={folderInputRef}
                  className="pp-open-folder-input"
                  value={folderPath}
                  aria-label="Folder path"
                  aria-invalid={folderError !== null}
                  spellCheck={false}
                  onChange={(event) => {
                    setFolderPath(event.target.value)
                    setFolderError(null)
                  }}
                  onKeyDown={onFolderKeyDown}
                />
                <button
                  type="button"
                  className="pp-icon-btn"
                  aria-label="Open folder"
                  title="Open folder"
                  onClick={confirmOpenFolder}
                >
                  <CornerDownLeft size={12} strokeWidth={1.8} />
                </button>
                {folderError !== null ? (
                  <span className="pp-open-folder-error" role="alert">
                    {folderError}
                  </span>
                ) : null}
              </div>
            ) : (
              <button
                type="button"
                className="pp-open-folder-trigger"
                onClick={() => setOpenFolder(true)}
              >
                <FolderOpen size={12} strokeWidth={1.7} aria-hidden="true" />
                <span>Open folder…</span>
              </button>
            )}
          </div>
        </div>
      ) : null}
    </div>
  )
}
