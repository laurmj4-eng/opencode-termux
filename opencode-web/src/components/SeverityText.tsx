import { Fragment, type ReactNode } from "react"
import { findSeverityTokens, leadingSeverity } from "../lib/severity"
import "./severity.css"

export function SeverityText({ text, className }: { text: string; className?: string }) {
  const lines = text.split("\n");

  return (
    <span className={className}>
      {lines.map((line, lineIndex) => {
        const tier = leadingSeverity(line);
        const tokens = findSeverityTokens(line);

        const content: ReactNode[] = []
        let cursor = 0;
        tokens.forEach((token, tokenIndex) => {
          if (token.start > cursor) {
            content.push(line.slice(cursor, token.start));
          }
          content.push(
            <span
              key={`t${tokenIndex}`}
              className={"sev-token sev-" + token.tier}
              data-sev={token.tier}
            >
              {line.slice(token.start, token.end)}
            </span>
          );
          cursor = token.end;
        });
        if (cursor < line.length) {
          content.push(line.slice(cursor));
        }
        if (content.length === 0) {
          content.push("");
        }

        const lineSpan = tier ? (
          <span key={`l${lineIndex}`} className={`sev-line sev-${tier}`} data-sev={tier}>
            {content}
          </span>
        ) : (
          <span key={`l${lineIndex}`}>{content}</span>
        );

        return (
          <Fragment key={`f${lineIndex}`}>
            {lineIndex > 0 ? "\n" : null}
            {lineSpan}
          </Fragment>
        );
      })}
    </span>
  );
}
