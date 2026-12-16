# Plans

Plan DAG definitions consumed by `tools/fleet-plan.ps1`.

## Schema

`plans/<plan_id>.json`:

```json
{
  "plan_id": "string",
  "version": 1,
  "quorum": 4,
  "nodes": [
    {
      "id": "string",
      "worker": "string",
      "model": "string",
      "depends_on": ["node-id"],
      "inputs": ["path"],
      "outputs": ["path"],
      "acceptance": "string",
      "budget": { "max_attempts": 3, "max_fallbacks": 2 }
    }
  ]
}
```

## Contract

- Top-level allowed keys: `plan_id`, `version`, `quorum`, `nodes`. Unknown keys are not allowed (`additionalProperties: false`).
- Node allowed keys: `id`, `worker`, `model`, `depends_on`, `inputs`, `outputs`, `acceptance`, `budget`. Unknown keys are not allowed (`additionalProperties: false`).
- `budget` allowed keys: `max_attempts`, `max_fallbacks`. Unknown keys are not allowed (`additionalProperties: false`).
- Required top-level fields: `plan_id`, `version`, `quorum`, `nodes`.
- Required node fields: `id`, `worker`, `model`, `depends_on`, `inputs`, `outputs`, `acceptance`, `budget`.
- Required budget fields: `max_attempts` (integer >= 1), `max_fallbacks` (integer >= 0).
- `depends_on`, `inputs`, and `outputs` must be arrays, not strings.
- Dependencies must reference existing node ids. Duplicate node ids, unknown dependencies, and cycles are invalid.
- `quorum` must be an integer >= 1 and must not exceed the number of distinct models in the plan.
- Distinct-model rule: two nodes may not share a model when neither is an ancestor of the other; `tools/fleet-plan.ps1` rejects a duplicate model in any dependency-ready set.
- The current validator enforces required fields, types, dependencies, cycles, and model diversity. Unknown-key rejection is a review/CI check until the validator is extended.

## Usage

```powershell
# Validate
powershell -NoProfile -ExecutionPolicy Bypass -File tools\fleet-plan.ps1 -Validate -Plan plans\p1-structural-v0.json

# Ready nodes (no state)
powershell -NoProfile -ExecutionPolicy Bypass -File tools\fleet-plan.ps1 -Ready -Plan plans\p1-structural-v0.json

# Ready nodes with state
powershell -NoProfile -ExecutionPolicy Bypass -File tools\fleet-plan.ps1 -Ready -Plan plans\p1-structural-v0.json -StateFile state.json

# Update node state
powershell -NoProfile -ExecutionPolicy Bypass -File tools\fleet-plan.ps1 -State -Plan plans\p1-structural-v0.json -StateFile state.json -Node leases -Status done -Artifacts piso-evidence\fleet\leases.json
```
