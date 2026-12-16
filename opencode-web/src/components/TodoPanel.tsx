import { Check, Circle, LoaderCircle, Minus } from "lucide-react";
import type { Todo } from "../lib/types";
import "./TodoPanel.css";

const STATUS_ORDER = ["in_progress", "pending", "completed", "cancelled"] as const;

export function TodoPanel(props: { todos: Todo[]; status: "idle" | "busy" | "retry" }) {
  const { todos, status } = props;
  const total = todos.length;
  const completed = todos.filter((todo) => todo.status === "completed").length;

  const rows = STATUS_ORDER.flatMap((group) =>
    todos
      .filter((todo) => todo.status === group)
      .map((todo) => ({ todo, group })),
  );

  return (
    <section className="todo-panel" aria-label="Plan">
      <header className="todo-head">
        <span className="todo-title">Plan</span>
        {total > 0 ? (
          <span className="todo-count" style={{ fontVariantNumeric: "tabular-nums" }}>
            {completed}/{total}
          </span>
        ) : null}
      </header>
      <div
        className="todo-track"
        role="progressbar"
        aria-label="Completed steps"
        aria-valuemin={0}
        aria-valuemax={100}
        aria-valuenow={total > 0 ? Math.round((completed / total) * 100) : 0}
      >
        <div className="todo-fill" style={{ transform: `scaleX(${total > 0 ? completed / total : 0})` }} />
      </div>
      {total === 0 ? (
        <p className="todo-empty">
          {status === "busy" ? "The agent has not published a plan yet." : "No active plan for this session."}
        </p>
      ) : (
        <ul className="todo-list">
          {rows.map(({ todo, group }, index) => (
            <li key={`${group}-${todo.id ?? todo.content}-${index}`} className={`todo-row todo-row-${group}`} title={todo.content}>
              <span className="todo-icon">
                {group === "in_progress" ? (
                  <LoaderCircle className="todo-spin" size={14} strokeWidth={2} aria-hidden="true" />
                ) : group === "completed" ? (
                  <Check size={14} strokeWidth={2} aria-hidden="true" />
                ) : group === "cancelled" ? (
                  <Minus size={14} strokeWidth={2} aria-hidden="true" />
                ) : (
                  <Circle size={14} strokeWidth={2} aria-hidden="true" />
                )}
              </span>
              <span className={`todo-dot todo-dot-${todo.priority}`} title={`${todo.priority} priority`} />
              <span className="todo-label">{todo.content}</span>
            </li>
          ))}
        </ul>
      )}
      {status === "retry" ? <footer className="todo-retry">Retrying model request</footer> : null}
    </section>
  );
}