# Godot game-dev skills shelf (default persona)

Third-party Godot 4.x Agent Skills vendored for the **default persona**. Unmodified copies of
the upstream skill directories, pinned by commit.

Registered through `persona/opencode.default.jsonc` -> `skills.paths` ->
`~/.config/opencode/default-persona-skills`. `opencode.sh` re-links every directory in this
shelf with `link_skill_tree` on each default-persona launch, so it survives persona switches.

| Upstream | Commit | License | Vendored |
| --- | --- | --- | --- |
| `gamedev-skills/awesome-gamedev-agent-skills` | `88cd631ecabe` (2026-12-13) | Apache-2.0 | 10 engine skills |
| `vl4dt/godot-skills` | `1ae280d35f2c` (2026-08-25) | MIT | 5 agent-workflow skills |

## Skills

| ID | Source | Use when |
| --- | --- | --- |
| `godot-gdscript` | awesome-gamedev | GDScript 2.0: static typing, `@export`/`@onready`, `await`, 3.x to 4.x porting |
| `godot-nodes-scenes` | awesome-gamedev | Scene tree, `instantiate()`, autoloads, broken `res://` paths and uids |
| `godot-3d-essentials` | awesome-gamedev | Camera3D, lights, WorldEnvironment, StandardMaterial3D, GridMap, headless 3D scene check |
| `godot-physics` | awesome-gamedev | 2D/3D bodies, Areas, collision layers/masks, raycasts, Jolt |
| `godot-signals-groups` | awesome-gamedev | Typed signals, `connect()` with Callables, event buses, `call_group` |
| `godot-resources` | awesome-gamedev | Custom Resources, `.tres`, shared vs `duplicate_deep()`, threaded loading |
| `godot-ui-control` | awesome-gamedev | Control anchors, Containers, Theme/StyleBox, focus, stretch, headless layout check |
| `godot-animation` | awesome-gamedev | AnimationPlayer, AnimationTree state machines, Tweens |
| `godot-export` | awesome-gamedev | Export templates, `export_presets.cfg` (desktop/Web/Android), CLI exports |
| `godot-gdscript-headless-testing` | awesome-gamedev | Headless SceneTree test runner that exits non-zero on failure for CI |
| `godot-headless-workflow` | vl4dt | Agent loop with no editor: `--check-only`, import, gdUnit4, safe `.tscn` hand-edits, Android/iOS export, mobile checklist |
| `godot-project-setup` | vl4dt | New-project scaffold: folders, `.gdignore`, export presets, `.gitignore` |
| `godot-input` | vl4dt | Input map, polling vs events, gamepad/virtual joystick, remapping, touch/multi-touch |
| `godot-debugging` | vl4dt | `print` vs `push_error`, debugger/profiler workflow, network and export troubleshooting |
| `godot-performance` | vl4dt | Profiling, pooling, instancing/LOD, draw calls, mobile performance settings |

## Why this selection

The active project is the 3D starter (`main.tscn`, `player.gd`) built phone-first on Godot 4.8
(Termux + Godot Android editor). This set covers the loop actually in use: scene/camera/physics
basics, GDScript, signals, resources, Control/touch UI, animation, Android and web export,
headless validation, plus the agent workflow (headless edit -> validate -> export), input,
debugging and mobile performance. 2D-only, C#, multiplayer, audio and shader skills were left
out to keep the advertised skill list lean; add one later by copying the upstream directory and
re-running the link step.

## Updating

1. Re-download the upstream tarballs at the desired commit.
2. Replace the matching directories under this shelf.
3. Update the commit pins in this README.
4. Re-run `opencode.sh` (default persona) or re-link manually; OpenCode reloads skills on config
   save and advertises them on the next model step.

## Licenses

- `LICENSE-Apache-2.0.txt` and `NOTICE-awesome-gamedev-agent-skills.txt` cover the
  `awesome-gamedev-agent-skills` skills.
- `LICENSE-MIT-vl4dt-godot-skills.txt` covers the `vl4dt/godot-skills` skills.

Skill bodies are unmodified copies; the license texts and NOTICE are retained as required.
