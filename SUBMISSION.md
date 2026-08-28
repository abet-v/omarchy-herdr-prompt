### Repository URL

https://github.com/abet-v/omarchy-herdr-prompt

### Category

Developer Tools

### Tags

ai, launcher, quickshell

### Suggest a missing tag

_No response_

### Maintainer notes

A Quickshell overlay, not a bar widget: summoned by a keybinding the user adds
themselves, so the plugin writes no Omarchy configuration.

Requires the Herdr CLI and server, Hyprland, jq, and GNU coreutils (`timeout`).
The agent it starts is whatever `omarchy default agent` reports, falling back to
`claude` when none is set; the kinds Herdr accepts are read off the Herdr binary
at send time rather than hardcoded.

Everything goes through the local Herdr CLI. It reads the workspace list when
summoned, and on an explicit send creates one tab and starts one agent in it. No
network requests, and nothing written outside Herdr.

### Submission checklist

- [x] The repository is public and contains installation and removal instructions.
- [x] I have documented the plugin license and any external dependencies.
- [x] I confirm that I own or have permission to submit this plugin and its preview assets.
- [x] The plugin does not overwrite user configuration without explicit consent.
- [x] I understand that approval is for listing and is not a security review.
