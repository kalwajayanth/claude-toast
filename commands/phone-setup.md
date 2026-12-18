---
description: Set up phone notifications for claude-toast (ntfy)
argument-hint: "[-Server <url>]"
---

Run this command and show the user its output unchanged:

```
powershell -NoProfile -ExecutionPolicy Bypass -File "${CLAUDE_PLUGIN_ROOT}/phone-setup.ps1" -DataDir "${CLAUDE_PLUGIN_DATA}" $ARGUMENTS
```

Without arguments it keeps the server set up before (the public ntfy.sh server the first time)
with a random topic. With `-Server <url>` it uses the user's own ntfy server, for example one on
a homelab reached over Tailscale. Never pass an access token here: it would be stored in this
chat. If the server needs one, ask the user to run
`phone-setup.ps1 -Server <url> -Token <token>` in their own terminal instead. Then tell the user
to subscribe to the printed topic in the ntfy app on their phone, and that a test push was sent.
