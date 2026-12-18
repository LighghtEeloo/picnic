# Security Policy

## Reporting a Vulnerability

If you discover a security issue in Picnic (for example, around ACP process isolation, camera permission handling, local storage path validation, or VOICEVOX archive verification), please report it privately via [GitHub Security Advisories](https://github.com/LighghtEeloo/picnic/security/advisories/new) rather than opening a public issue.

Please include:

- A clear description of the issue and its impact
- Reproduction steps or a minimal proof of concept
- Your macOS version and Picnic version

## Security Model Summary

- Camera preview stays local; images are sent to the selected local command only after explicit user confirmation.
- Picnic launches each command directly in a fresh `0700` working directory. Built-in integrations disable or reject tool, MCP, file, terminal, and permission requests.
- Choose only trusted custom commands. They run with your user permissions and can access files, use the network, and retain images. Arguments are stored in preferences and should never contain secrets.
- Optional VOICEVOX engine downloads are pinned to exact release filenames, byte sizes, and SHA-256 digests before extraction.
