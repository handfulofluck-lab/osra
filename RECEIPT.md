# Parent internet controls · #982

Source `e76ade57c305dda10168f82ad2837a211924b1ad`. All 28 captures use synthetic Flutter fixtures. No device or backend was used.

The first six rows cover the additional UI review cases. Screen Time offers the inverse action for a partial pause. Both dashboards show the actual receipts. Only the status label is a live region. Screen reader audio still needs a device check.

| Scenario | English | Arabic |
|---|---|---|
| All confirmed pause | [light 100%](receipt_confirmed_en_light_100.png) | [light 200%](receipt_confirmed_ar_light_200.png) |
| Resume waiting | [light 100%](receipt_waiting_en_light_100.png) | [light 200%](receipt_waiting_ar_light_200.png) |
| No devices confirmed | [light 100%](receipt_unconfirmed_en_light_100.png) | [light 200%](receipt_unconfirmed_ar_light_200.png) |
| Three devices, one excluded | [light 100%](receipt_mixed_en_light_100.png) | [light 200%](receipt_mixed_ar_light_200.png) |
| Legacy dashboard, partial pause | [light 200%](receipt_legacy_en_light_200.png) | [light 200%](receipt_legacy_ar_light_200.png) |
| Screen Time, partial pause | [light 200%](receipt_screenTime_en_light_200.png) | [light 200%](receipt_screenTime_ar_light_200.png) |
| Pause, one excluded | [dark 100%](receipt_pause_en_dark_100.png) · [dark 200%](receipt_pause_en_dark_200.png) · [light 100%](receipt_pause_en_light_100.png) · [light 200%](receipt_pause_en_light_200.png) | [dark 100%](receipt_pause_ar_dark_100.png) · [dark 200%](receipt_pause_ar_dark_200.png) · [light 100%](receipt_pause_ar_light_100.png) · [light 200%](receipt_pause_ar_light_200.png) |
| Resume, one excluded | [dark 100%](receipt_resume_en_dark_100.png) · [dark 200%](receipt_resume_en_dark_200.png) · [light 100%](receipt_resume_en_light_100.png) · [light 200%](receipt_resume_en_light_200.png) | [dark 100%](receipt_resume_ar_dark_100.png) · [dark 200%](receipt_resume_ar_dark_200.png) · [light 100%](receipt_resume_ar_light_100.png) · [light 200%](receipt_resume_ar_light_200.png) |

## SHA-256

```text
fa70a3028c2d9d139647c6662884a48ab2564910180d41227d32a3818cd11c3c  receipt_confirmed_ar_light_200.png
8f33deb65f2c3d33eb7ce6d809e6054fc9a07b24a9437da5dbd365984f1251e4  receipt_confirmed_en_light_100.png
e72faf0e43af231a06e9775070e6de11f45310104f54cb1c296ba3f28fa8d09e  receipt_legacy_ar_light_200.png
b92e4b9901441bb50daf5d2328e55b7fe36ccb73cb545780c1fbf708c0dee36c  receipt_legacy_en_light_200.png
f0e0d8704def59e229b0ea1349bab2393ef3a0cfc9fcc84e733687e7f6415a9a  receipt_mixed_ar_light_200.png
13bdaee7f285e5543056387856f916a10a31e7f403a9fa83e67d07247a5e4a99  receipt_mixed_en_light_100.png
76ad5677b31d4c63b00b3d3d73ea723c196f9e6921a2101b365298f6c386c060  receipt_pause_ar_dark_100.png
ae36b44c42a07424e1676507c56ea3e24e9513ca90b8280b9b0c56b0d4aa8722  receipt_pause_ar_dark_200.png
4ae09b541b11446cce029391f54b3c0a40221b02ddec88ed9b01e9f5c3d0e874  receipt_pause_ar_light_100.png
69d89399e576c04d28bc7f3fa40e38ef4a6130c8bd9a124ab95acb21402115f8  receipt_pause_ar_light_200.png
b66684d992b22162e897e4158d14cf538e1c7f4974663f58c0a091b1a91fde39  receipt_pause_en_dark_100.png
0e690d14be9689114c71c95f452063861542f705c6743a19ae2950188f9da21e  receipt_pause_en_dark_200.png
8946fd412758b8fc9acd8f106c5f2b9ab924f4f92405c798d12a12639f474ab5  receipt_pause_en_light_100.png
9afdbe6afc15b3f706e80f34a1338068d3e9d8c7d0c7c259b0c5d3d1f62fa2a9  receipt_pause_en_light_200.png
3d167a91828a6380f9c2df930e6d7b1d44193e0c6ab28c23d96504ac3e393b9a  receipt_resume_ar_dark_100.png
8921d09557762d2ee2da5207ec2ace816d300df81a96c6f696ea4c8500523e6b  receipt_resume_ar_dark_200.png
7ed1f584f50e0c9436c0f7de0d69df430987177bf732a6c7191c3e8685c0cd3a  receipt_resume_ar_light_100.png
0170eeaeda80197a0350c67c1386a11326f1338248894d9d8e7bd6af02cb2b15  receipt_resume_ar_light_200.png
20661e680bf624c9bc691435c4d7e7891fc878b0647cadccb3319fa31d4e5f18  receipt_resume_en_dark_100.png
01d16e9530b731b16b40eb00e64f10ed23a7f3449a618fba26ef3036c1530880  receipt_resume_en_dark_200.png
d22e3838cc8e88484ded26e09be4a353d4c09d387580f6616f7b30f7df429afe  receipt_resume_en_light_100.png
d8b593989f7571810d1312c55edb57957a52b89c2eaca2722493aa71f24a56b9  receipt_resume_en_light_200.png
7d0cbdb8b2d9b61be0f118e8ddecf50f47b97dd6acdb69759f21c017ad71ac0f  receipt_screenTime_ar_light_200.png
0de5053a9412c84bb8aaebf28aa01ff7d7e58c58c56840ae650aa57c615c7a45  receipt_screenTime_en_light_200.png
b16082b54b8ca2ed1c71c77c93374480003180cbc0e5eb9b43af882c7a88c9d0  receipt_unconfirmed_ar_light_200.png
7cc4b3a4673b13756f5d97f2cc23c16cb9d6bd3eb85fac084777352bc9da9b32  receipt_unconfirmed_en_light_100.png
9e504e3e7106ebb1f6d8926d01701c15479ffbe8870d2d3ca6dcb463a3745aea  receipt_waiting_ar_light_200.png
4c0411fbce2db30bbc2219d535915deae1cb18800fd7829bc03d84d5c13ec6b7  receipt_waiting_en_light_100.png
```
