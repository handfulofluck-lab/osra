### Security — the server image carries Alpine's repaired busybox (#637)
- AWS's scan of the Node 24 image found no critical and three high findings, all in busybox. The image now asks for the
  release that repairs them, 1.38.0-r13, instead of waiting for the next Node base image.
