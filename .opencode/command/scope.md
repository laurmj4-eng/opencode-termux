---
description: Validate targets against engagement scope before testing.
---

Validate the target against the engagement scope. Check:

1. Is the target in the declared scope?
2. Is the target a direct subdomain of the declared target?
3. Is the target a third-party service outside scope?

If in scope: proceed with testing.
If out of scope: report [BLOCKED] and do not test.
If ambiguous: ask the operator to clarify.

Target: $ARGUMENTS
