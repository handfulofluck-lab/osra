### API — protection ends cleanly on the device
- When the owner withdraws consent, a device's signed-in read of its rules or commands answers 428 with
  `protectionEnded: true` and `endKind: "final"`. Every other 428 comes without them and only pauses the device.
- While protection is off, the commands read stays a 428 and carries the parent's waiting `unlock`, `resume`,
  `resume_internet`, `sos_clear` and `stop_ring` in `releaseCommands`, each once and none after its time. Only a call with
  `release=1` gets them; for an older app version they stay waiting.
- When consent is withdrawn, waiting `lock`, `pause`, `pause_internet`, `ring`, `locate_now`, `bonus_time` and
  `wind_down` commands expire. They do not come back when consent is given again.
- While protection is off, "Device stopped reporting" is not sent and the device's status stays: the server itself refuses
  the reports. After a new start the normal silent time counts from that start. The report of a removed app is unchanged.
