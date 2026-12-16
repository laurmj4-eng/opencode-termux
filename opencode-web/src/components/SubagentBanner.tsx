import { CornerDownLeft } from "lucide-react";
import "./SubagentBanner.css";

export interface SubagentBannerProps {
  title: string;
  agent?: string;
  parentTitle: string;
  onBack: () => void;
}

export function SubagentBanner({ title, agent, parentTitle, onBack }: SubagentBannerProps) {
  return (
    <div className="subagent-banner" role="region" aria-label="Subagent transcript">
      <div className="sb-meta">
        <CornerDownLeft size={14} strokeWidth={1.9} className="sb-icon" aria-hidden="true" />
        <span className="sb-label">Viewing subagent</span>
        {agent ? <span className="sb-agent">{agent}</span> : null}
        <span className="sb-title" title={title}>
          {title}
        </span>
      </div>
      <button
        type="button"
        className="btn subagent-banner-back"
        onClick={onBack}
        aria-label={`Back to ${parentTitle}`}
      >
        Back to {parentTitle}
      </button>
    </div>
  );
}
