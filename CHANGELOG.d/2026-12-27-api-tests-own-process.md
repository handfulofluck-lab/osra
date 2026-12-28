### API tests — each test file runs in a process of its own
- A test run could end with exit 134 or 139 although no test had failed: Vitest stopped a short file while Prisma's
  native engine was still starting. Each file now has its own process, so this can't end the whole run. Tests only.
