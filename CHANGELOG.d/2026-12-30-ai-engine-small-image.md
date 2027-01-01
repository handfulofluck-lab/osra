### Security

- **AI engine (production image):** it is now built on a base without a shell, Perl or system tools and runs as a user without rights. Staging keeps the full image. Both bases are pinned by digest.
