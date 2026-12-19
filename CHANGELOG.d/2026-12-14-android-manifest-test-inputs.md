### Android build — rerun local checks after manifest edits (#753)
- Play and Full JVM tests now track the source manifests, all four merged manifests and explicit manifest overrides. Touching a source manifest also triggers a fresh run.
- A local regression check verifies that replacing an override at the same path catches an invalid RingActivity task affinity.
