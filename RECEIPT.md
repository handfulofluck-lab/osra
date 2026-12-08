# PR #985 — P07 saved-place and exact-pin review

Exact product head: `c6720520ed5d32aea9300ab19165169f63953856`

The 32 PNGs render the actual Flutter P07 Home child card and FamilyMapScreen with synthetic data. The test launcher declines the system Maps handoff so the app’s in-app fallback is visible. No live map tile network, paired handset or real family data was used.

Tests confirmed the location hit target is at least 48 dp, the child header has a separate route, and the location row opens at the reported unrounded coordinates with the supplied accuracy. A regression test verifies the focused named pin is anchored to the fix with no duplicate and remains distinct if the current ping moves.

88 focused Flutter tests passed, including the capture fixture.

| Variant | At | Near | No current label | Map |
| --- | --- | --- | --- | --- |
| en-light-390-100 | [At](home-at-en-light-390-100.png) | [Near](home-near-en-light-390-100.png) | [Old](home-old-en-light-390-100.png) | [Pin](map-pin-en-light-390-100.png) |
| en-light-320-200 | [At](home-at-en-light-320-200.png) | [Near](home-near-en-light-320-200.png) | [Old](home-old-en-light-320-200.png) | [Pin](map-pin-en-light-320-200.png) |
| en-dark-390-100 | [At](home-at-en-dark-390-100.png) | [Near](home-near-en-dark-390-100.png) | [Old](home-old-en-dark-390-100.png) | [Pin](map-pin-en-dark-390-100.png) |
| en-dark-320-200 | [At](home-at-en-dark-320-200.png) | [Near](home-near-en-dark-320-200.png) | [Old](home-old-en-dark-320-200.png) | [Pin](map-pin-en-dark-320-200.png) |
| ar-light-390-100 | [At](home-at-ar-light-390-100.png) | [Near](home-near-ar-light-390-100.png) | [Old](home-old-ar-light-390-100.png) | [Pin](map-pin-ar-light-390-100.png) |
| ar-light-320-200 | [At](home-at-ar-light-320-200.png) | [Near](home-near-ar-light-320-200.png) | [Old](home-old-ar-light-320-200.png) | [Pin](map-pin-ar-light-320-200.png) |
| ar-dark-390-100 | [At](home-at-ar-dark-390-100.png) | [Near](home-near-ar-dark-390-100.png) | [Old](home-old-ar-dark-390-100.png) | [Pin](map-pin-ar-dark-390-100.png) |
| ar-dark-320-200 | [At](home-at-ar-dark-320-200.png) | [Near](home-near-ar-dark-320-200.png) | [Old](home-old-ar-dark-320-200.png) | [Pin](map-pin-ar-dark-320-200.png) |

## SHA-256

```text
69dfc146e7a8ddc04aa829bc6a7b30058e3e9cddde83129de0a341da2f022198  home-at-en-light-390-100.png
7c7c35f1efeefddcb97c4e8da429d6be37b4c1fb2c8bff1d9b090fce59e92289  home-near-en-light-390-100.png
afa6b4a5ac10f1cfa8b12e8e6020519c33c01cdc6809e6b1c3a8b263506329e0  home-old-en-light-390-100.png
a3fc3a7f93ad0818ef5c04eaca72651e1a1d3d888e479135e72e8414b9cb304f  map-pin-en-light-390-100.png
0ec0dad65039d63a09192b332d0be403fb98abdd05565e2aab68653359bdf2e9  home-at-en-light-320-200.png
d9427d17488c1b853173b3708daa783d808f95a39d6cb87a64cdc0e1c407a29f  home-near-en-light-320-200.png
2eb4035813cc133934f0e43ae98bb8145b7565802e73716784116e0de68ffee3  home-old-en-light-320-200.png
ca13ee60c0398e0d99a9c1bb8787efc3c6c413dd0f2d02460ecea998981c40ee  map-pin-en-light-320-200.png
9526f7f026fb73d232f6b0bf73ce9eb39c0980d7a480628b60150f05f721b02a  home-at-en-dark-390-100.png
a62a52d95db36cad0e369cc93f8166b8b5b0a63c92a815852440ddc19bdea308  home-near-en-dark-390-100.png
71eda1153b5e6307234906c4d14dc659edc7e06b6dc78c767aaaea402fac044c  home-old-en-dark-390-100.png
3c933f30300e3a120c76b198c3f6331495586c2f93bda3210280d04ca715e7c2  map-pin-en-dark-390-100.png
c1517a93ea49bf936403419abc6a4a3d8bff36b783a8bb5e5a0bf3589525a028  home-at-en-dark-320-200.png
32302882a99d61f83a47a9c061886b099ef72b6f84cf355334159574c824f3f7  home-near-en-dark-320-200.png
9d5f96e11cab7845407c5dfe4e4970468f8273e6b7bf8df273d6aad131b1a873  home-old-en-dark-320-200.png
f4ba16091be7feeda36729370c67df4a750ac49217e902c802abc52fda18f230  map-pin-en-dark-320-200.png
75c258371e6f96072473c12cb2535b17ede961744fe90b626eff476d04c43b97  home-at-ar-light-390-100.png
f5e92e77f4fbe1627ce33dd9cf2124fda3ef3201b5571b31e0840d1e5fe0fb0d  home-near-ar-light-390-100.png
d173268ab5e9deccd973a8e5175ba9634617965377857be98ecb6298f2d24c21  home-old-ar-light-390-100.png
bc5962fe75198a51ac3cd51d4d4c8ce00cd93810ab617f19ff2ac8053e652811  map-pin-ar-light-390-100.png
e816db8ed27a3f97ffe6084129a4097db27f8282ed938ffb5f38f602a3074de8  home-at-ar-light-320-200.png
ade85177ebfe889c4b17bc7f4cd7f0c7b38ebc56ca633902ccf9d00bec13f4bf  home-near-ar-light-320-200.png
8e5fdec1095d3b3a1464318a317d82c8f9b6addb3e7f0d397036ebd8f887ee51  home-old-ar-light-320-200.png
404f4e223990e9623e8cbb79ce3c6d5cb1931746094816ef4976c5e0699b6f99  map-pin-ar-light-320-200.png
c5aceabfedc69e06bf1c0ffe25ae5be92d7cc010a779b0afde47f623be439ded  home-at-ar-dark-390-100.png
592de6bd41ce1e2000f71e17ddfe98936c86387507d600e84de6a257df4e934e  home-near-ar-dark-390-100.png
623063a8ae61c3b3a7d60bdafc56258a8bf704a0f9b1970107624aa6fbce6e09  home-old-ar-dark-390-100.png
2789d8b907eec50330019efbc695174d24589e6679e96859df276710d6339729  map-pin-ar-dark-390-100.png
d3b341d344a15d58a8cbe135738d585a7d19ee2832437ed07aef20015062cd04  home-at-ar-dark-320-200.png
5b039bb4f164c04883afbe73415856db6c75bee6491a5f5dbb77b618e7750aff  home-near-ar-dark-320-200.png
4f52f95b6e5f8b8338701fd30243ecb5421004c430ed9a6a222df546940a15e1  home-old-ar-dark-320-200.png
f6b313c23f9fbf8be178c20a02ddf0663e6f1f2c218c8ec1136a77d78361c5bf  map-pin-ar-dark-320-200.png
```
