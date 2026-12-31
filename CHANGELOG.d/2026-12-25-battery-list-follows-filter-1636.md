### Android: no wrong battery warning on Xiaomi phones after an update (#1636)

- On Xiaomi phones the system puts OSRA Kids on Android's battery list and takes it off again by itself, mostly when OSRA's web filter stops and starts, although the parent's "No restrictions" stays set. Once the parent has confirmed Xiaomi's battery page and Autostart is on, this no longer counts as a lost setting: no notice on the child's phone and no alert for the parent.
- A warning an earlier version gave by mistake goes away, and one that was still waiting to be sent is dropped.
- The confirmation belongs to one child. It stays when the phone is paired with the same child again. For another child, also a brother or sister, the setup asks once more, and so it does once for a confirmation given in an earlier version. Asking again is not a lost setting, so no alert is sent for it.
- Other phones, Xiaomi phones without a confirmed battery page, and those with Autostart off are warned as before.
