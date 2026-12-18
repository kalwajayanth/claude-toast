---
description: Set up phone notifications for claude-toast (ntfy)
argument-hint: "[-Server <url> -Token <token>]"
---

Run this command and show the user its output unchanged:

```
powershell -NoProfile -ExecutionPolicy Bypass -File "${CLAUDE_PLUGIN_ROOT}/phone-setup.ps1" -DataDir "${CLAUDE_PLUGIN_DATA}" $ARGUMENTS
```

Without arguments it uses the public ntfy.sh server with a new random topic. With
`-Server <url>` (and `-Token <token>`) it uses the user's own ntfy server, for example one on a
homelab reached over Tailscale. Then tell the user to subscribe to the printed topic in the ntfy
app on their phone, and that a test push was sent.
