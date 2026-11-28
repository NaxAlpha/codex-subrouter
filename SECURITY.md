# Privacy and security

The helper changes the root model/provider fields in your existing Codex config,
records local model choices, and creates local config backups. It does not read
Keychain credentials directly, send telemetry, rewrite chat history, or patch
Codex.

Validation verifies the desktop app and bundled executable against OpenAI's
Apple code-signing identity. It invokes Codex's startup check in the selected
Codex home with temporary command-line model and provider overrides and a
restricted environment. Codex startup can consult the selected home's
configuration, credential helpers, and administrator policies.

Full configuration backups may contain private project paths or inline secrets
from your configuration. Model preferences, reminders, and backups stay local.
Do not upload them, auth files, databases, or unredacted error details to issues.

Before filing a security report, remove tokens, account identifiers, local paths,
and chat content. Use the repository's private vulnerability-reporting feature
if enabled. Otherwise request a private contact route without posting the
vulnerability details publicly.

Hourly check-ins are opt-in. Account discovery reads CodexBar’s local managed
account registry. Before starting a check-in, SubRouter checks the native
ChatGPT login mode, email, and workspace from the owner-only managed auth file
against that registry. The signed bundled Codex CLI uses and may refresh the
credentials in that home. SubRouter does not copy or transmit credentials.
Each run uses an empty working directory, a read-only sandbox, ephemeral
sessions, and a restricted environment. The menu stores only managed account
IDs and check-in statuses and times. It does not show raw CLI diagnostics.

The project distributes source. The build script uses an ad-hoc signature for
local development builds.
