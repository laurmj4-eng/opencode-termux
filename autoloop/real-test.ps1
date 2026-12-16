# Real-CLI test harness: runs the autoloop supervisor in a visible terminal so the
# opencode TUI has a real console (the launcher refuses to start without one).
# Do NOT pipe through Tee: the TUI paints megabytes and the pipe backpressure
# raises EAGAIN on stdout. Structured events go to autoloop.log instead.
Set-Location -LiteralPath $PSScriptRoot
node supervisor.mjs config.real.json
