# Android calls and texts setup receipt

These eight raw PNGs show the calls and texts done state for OSRA pull request #1340. The Android source tree is commit `e132b3588d44e40f2d5ddbaac297aa58efa44717`.

The temporary Full Debug fixture rendered the production `OnboardingFamilyAgreementScreen`, theme and English and Arabic resources. The fixture supplied a completed permission state and three synthetic family rules. It used the production Pairing activity's no-action-bar theme. The Full variant has both capture capabilities, so production logic supplies no limited-build capture notice.

The Android 35 emulator used 320 dpi, with 390×844 dp at 100% text scale and 320×568 dp at 200%. The images record English and Arabic in light and dark mode. The calls and texts done line and the finish button are visible in all eight images. The Arabic done line wraps at 200% and remains fully visible. On the smaller screen the rules card is below the first viewport.

The activity was isolated to a disposable emulator and had no internet permission, network connection, pairing or actual grants. Only screenshots are included here. The fixture and build were never committed. This receipt covers rendering. The Redmi MIUI warning and physical permission behavior remain the scheduled device rows.

## Image SHA-256

```text
b3b6c663bdc7033970b255110b1d859532cbd7b4da2e3ba624ff20a788ef944d  ./320-ar-dark.png
df192f3e8af540d29a58e3af3f79983ab752b7350792080836db522975575397  ./320-ar-light.png
c508bedb0af7b17962b3fa56d483ed83b6d816ac6e7ab7ac5ce7c9545d248cd2  ./320-en-dark.png
939ee21a041954ee1fc2f880df6b87cbca1dd946d86d697be9890e9a7ce34e32  ./320-en-light.png
18d49e6732241d429fe516525b710d1724de3fe2395b199a76c5255eadb347f2  ./390-ar-dark.png
0a69373fb7e457181696643a5a2013a807e0be0a698e563896d9b493b2d30716  ./390-ar-light.png
866bfc737232224a13b3398b04d9b9666b0e9b1f492c0eb66b72010b54f7860a  ./390-en-dark.png
536fd13b8012d9164347d0e149bf21ddde69a85ddbf82d2702744db79eb3fc76  ./390-en-light.png
```
