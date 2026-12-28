### Hosting: an optional upper limit for the server roles (#637)
- `infra/terraform/base` and `env` take `permissions_boundary_arn` and put it on every role they make. Without it, which is the default, no role changes.
- A test counts the roles in the source, so a new role can't be added without it.
