### Updates for Mac and Windows: one script signs them, away from GitHub (#628, #626)
- `scripts/sign-update-manifest.mjs` writes and signs the file that names the newest OSRA for a computer. It refuses a package that isn't ours, an older build, another platform and a wrong key, and it never runs in CI. There is no key yet.
