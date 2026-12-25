### Android: no wrong battery warning on Xiaomi phones after an update (#1636)

- On Xiaomi phones the system takes OSRA Kids off Android's battery list whenever OSRA's web filter connects, although the parent's "No restrictions" stays set. Once the parent has confirmed Xiaomi's battery page, this no longer counts as a lost setting: no notice on the child's phone and no alert for the parent.
- A warning an earlier version gave by mistake goes away, and one that was still waiting to be sent is dropped.
- The confirmation stays when the phone is paired again, because the setting belongs to the phone.
- Other phones, and Xiaomi phones without a confirmed battery page, are warned as before.
