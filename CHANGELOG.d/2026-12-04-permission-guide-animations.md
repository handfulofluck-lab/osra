### Child Full (staging): animated permission guides

- Before each permission screen in setup, the Full staging build plays a short offline animation of the steps on this phone (Samsung One UI, Xiaomi/Redmi MIUI/HyperOS, or stock Android 13-16), with Replay, Skip and Continue.
- It plays once per permission. Whatever the guide returns, the permission screen opens exactly as before; the #1208 order and checks are unchanged.
- OFF in Play and production builds (`PERMISSION_GUIDE_ENABLED`). Captions are English only for now; Redmi screens are not yet verified on a real phone.
