### API — QA probe coverage for `unknown_contact` under #1372
- `services/api/scripts/qa-probe.mjs` keeps `I category "unknown_contact" accepted` by sending `unknown_contact` for consented non-US Family B child `kidB`, and adds `I category "unknown_contact" refused for US child (403 calls_and_texts_not_available)` on US child `kidA`.
