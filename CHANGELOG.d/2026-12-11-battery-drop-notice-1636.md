### Child Android — battery notice after Android drops the exemption (#1636)
- When Android stops exempting OSRA from battery limits after an update or a restart (seen on Xiaomi), the child phone now shows one "Battery setting changed" notice that opens OSRA, in all 7 languages. One notice per drop; it is withdrawn when the exemption is back.
- The 15-minute health tick now records the exemption baseline and catches a drop that lands a few seconds after the update.
- A Xiaomi phone whose battery step was only ever confirmed in the phone's own battery screen is not notified.
