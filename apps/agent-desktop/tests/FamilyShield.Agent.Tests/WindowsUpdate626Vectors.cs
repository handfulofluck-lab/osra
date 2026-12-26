// Test-only Ed25519 vectors for #626 (generated with Node crypto; no secret here).
namespace FamilyShield.Agent.Tests;

internal static class WindowsUpdate626Vectors
{
    internal const string M1 = "8fbf47ba112f649fe11e953becfa5748d9670bd2ceae4d6f00ccd70a8f30c94f";
    internal const string M2 = "f262a109791893fa2cc835190b4938f9e71a0438a4cc15f75dcf06474335eac0";

    internal static readonly byte[] ValidJson = System.Text.Encoding.UTF8.GetBytes("{\"schema\":1,\"platform\":\"windows\",\"keyId\":\"m1\",\"version\":\"0.2.5\",\"build\":5,\"url\":\"https://osratech.com/windows/OSRA-Kids-0.2.5-win-x64-signed.msi\",\"size\":123456,\"sha256\":\"abababababababababababababababababababababababababababababababab\",\"urgent\":false,\"releasedAt\":\"2026-12-25T00:00:00.000Z\",\"expiresAt\":\"2027-01-24T00:00:00.000Z\"}");
    internal static readonly byte[] ValidSig = Convert.FromHexString("54e67a0e124322cd1f7e61d3312596c9d730e99aefd6dfde4a4e38853ce305a1efad36ac0578d147894a756076db57d6719c15f3b546020bc91d50ca1bfa4a0a");

    internal static readonly byte[] ExpiredJson = System.Text.Encoding.UTF8.GetBytes("{\"schema\":1,\"platform\":\"windows\",\"keyId\":\"m1\",\"version\":\"0.2.5\",\"build\":5,\"url\":\"https://osratech.com/windows/OSRA-Kids-0.2.5-win-x64-signed.msi\",\"size\":123456,\"sha256\":\"abababababababababababababababababababababababababababababababab\",\"urgent\":false,\"releasedAt\":\"2026-11-01T00:00:00.000Z\",\"expiresAt\":\"2026-12-24T23:00:00.000Z\"}");
    internal static readonly byte[] ExpiredSig = Convert.FromHexString("f293d4a7507d5c373348b38c7775c6ef7ef6934dc45d167c7675e06bae7bd268c3e8d2c78ecdc114a83c08ecbe28daf8730f2e0ccdb21b65668befcd4ee96c0f");

    internal static readonly byte[] WrongPlatformJson = System.Text.Encoding.UTF8.GetBytes("{\"schema\":1,\"platform\":\"macos\",\"keyId\":\"m1\",\"version\":\"0.2.5\",\"build\":5,\"url\":\"https://osratech.com/windows/OSRA-Kids-0.2.5-win-x64-signed.msi\",\"size\":123456,\"sha256\":\"abababababababababababababababababababababababababababababababab\",\"urgent\":false,\"releasedAt\":\"2026-12-25T00:00:00.000Z\",\"expiresAt\":\"2027-01-24T00:00:00.000Z\"}");
    internal static readonly byte[] WrongPlatformSig = Convert.FromHexString("e79359d133afec2e856476f542dabfdf0ac94e401f1b5627dbbd106ffa42a666313a972b5390593630f8222d5753e7c75c6eb290c40389c6567bca846359bb00");

    internal static readonly byte[] BadUrlJson = System.Text.Encoding.UTF8.GetBytes("{\"schema\":1,\"platform\":\"windows\",\"keyId\":\"m1\",\"version\":\"0.2.5\",\"build\":5,\"url\":\"https://evil.example/windows/OSRA-Kids-0.2.5-win-x64-signed.msi\",\"size\":123456,\"sha256\":\"abababababababababababababababababababababababababababababababab\",\"urgent\":false,\"releasedAt\":\"2026-12-25T00:00:00.000Z\",\"expiresAt\":\"2027-01-24T00:00:00.000Z\"}");
    internal static readonly byte[] BadUrlSig = Convert.FromHexString("f90638bcb66b426fdcc8c7c267a1f4a58215883aba33b7d0ec50d809cba1f09dbf3206074786eb3f1923df560503e0782e4dfb3ff5aa735dd34c1ee4f6ac7902");

    internal static readonly byte[] BadUrlDotDotJson = System.Text.Encoding.UTF8.GetBytes("{\"schema\":1,\"platform\":\"windows\",\"keyId\":\"m1\",\"version\":\"0.2.5\",\"build\":5,\"url\":\"https://osratech.com/windows/../windows/OSRA-Kids-0.2.5-win-x64-signed.msi\",\"size\":123456,\"sha256\":\"abababababababababababababababababababababababababababababababab\",\"urgent\":false,\"releasedAt\":\"2026-12-25T00:00:00.000Z\",\"expiresAt\":\"2027-01-24T00:00:00.000Z\"}");
    internal static readonly byte[] BadUrlDotDotSig = Convert.FromHexString("9aff504b9a8693d46a2ab3d682ec87aef3cec9f6c5e6ecb68064998d1425631594a761ff90dda46a2e80061c7c8277d9593d6348fc4fab0cbcaaaeeea9352a01");

    internal static readonly byte[] KeyIdMismatchJson = System.Text.Encoding.UTF8.GetBytes("{\"schema\":1,\"platform\":\"windows\",\"keyId\":\"m2\",\"version\":\"0.2.5\",\"build\":5,\"url\":\"https://osratech.com/windows/OSRA-Kids-0.2.5-win-x64-signed.msi\",\"size\":123456,\"sha256\":\"abababababababababababababababababababababababababababababababab\",\"urgent\":false,\"releasedAt\":\"2026-12-25T00:00:00.000Z\",\"expiresAt\":\"2027-01-24T00:00:00.000Z\"}");
    internal static readonly byte[] KeyIdMismatchSig = Convert.FromHexString("e38a005f08eb8dadd8f7c3a8b597ab0ccf6d2efa47e0fe21f280428246ef16b4fbfdd044631c8eb022f2a82ebdd8cee71b2057dffb14f1c2edee9b06e590e90a");

    internal static readonly byte[] VersionBuildMismatchJson = System.Text.Encoding.UTF8.GetBytes("{\"schema\":1,\"platform\":\"windows\",\"keyId\":\"m1\",\"version\":\"0.2.5\",\"build\":6,\"url\":\"https://osratech.com/windows/OSRA-Kids-0.2.5-win-x64-signed.msi\",\"size\":123456,\"sha256\":\"abababababababababababababababababababababababababababababababab\",\"urgent\":false,\"releasedAt\":\"2026-12-25T00:00:00.000Z\",\"expiresAt\":\"2027-01-24T00:00:00.000Z\"}");
    internal static readonly byte[] VersionBuildMismatchSig = Convert.FromHexString("6636ed6419c65e73f0b95c58a4263d5d6facf1747a481cd1b423af7b7e990b8e1aa9522678b6f61f9b94c3eed276ce20180eda98747f00a1da1929f3cdad9c03");

    internal static readonly byte[] NewerJson = System.Text.Encoding.UTF8.GetBytes("{\"schema\":1,\"platform\":\"windows\",\"keyId\":\"m1\",\"version\":\"0.2.6\",\"build\":6,\"url\":\"https://osratech.com/windows/OSRA-Kids-0.2.6-win-x64-signed.msi\",\"size\":123456,\"sha256\":\"cdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcd\",\"urgent\":false,\"releasedAt\":\"2026-12-25T06:00:00.000Z\",\"expiresAt\":\"2027-01-24T00:00:00.000Z\"}");
    internal static readonly byte[] NewerSig = Convert.FromHexString("80889832f1a0b70c16b11437c8cf57c95811d192060e7d9494663ff60143dfaf4b2c23a9368866f0b6c92ea81d986442c16454565e0b79d565a1dcb71299510a");

    internal static readonly byte[] M2KeyJson = System.Text.Encoding.UTF8.GetBytes("{\"schema\":1,\"platform\":\"windows\",\"keyId\":\"m2\",\"version\":\"0.2.7\",\"build\":7,\"url\":\"https://osratech.com/windows/OSRA-Kids-0.2.7-win-x64-signed.msi\",\"size\":123456,\"sha256\":\"abababababababababababababababababababababababababababababababab\",\"urgent\":false,\"releasedAt\":\"2026-12-25T00:00:00.000Z\",\"expiresAt\":\"2027-01-24T00:00:00.000Z\"}");
    internal static readonly byte[] M2KeySig = Convert.FromHexString("bd90d26750ac4599fd8929398bc4c44eaaeb2abdfda6912669db78f7ffa6ad5cf313b47d58e70c3a10245b448f1afe5de29f0d421eb65084cacb5b0226bf3405");

    internal static readonly byte[] StagingJson = System.Text.Encoding.UTF8.GetBytes("{\"schema\":1,\"platform\":\"windows\",\"keyId\":\"m1\",\"version\":\"0.2.5\",\"build\":5,\"url\":\"https://osratech.com/windows/staging/OSRA-Kids-0.2.5-staging-x64.msi\",\"size\":123456,\"sha256\":\"abababababababababababababababababababababababababababababababab\",\"urgent\":false,\"releasedAt\":\"2026-12-25T00:00:00.000Z\",\"expiresAt\":\"2027-01-24T00:00:00.000Z\"}");
    internal static readonly byte[] StagingSig = Convert.FromHexString("09bfc82dac8c6e94b524e5b8045ae74ca45bc2344bce2df7026ea8cacba45e1728629322af64028f3310b50c2c300f65f38d78eb5dc10c0e2388c8de47c3e00b");

    internal static readonly byte[] BuildTooBigJson = System.Text.Encoding.UTF8.GetBytes("{\"schema\":1,\"platform\":\"windows\",\"keyId\":\"m1\",\"version\":\"0.2.10000\",\"build\":10000,\"url\":\"https://osratech.com/windows/OSRA-Kids-0.2.5-win-x64-signed.msi\",\"size\":123456,\"sha256\":\"abababababababababababababababababababababababababababababababab\",\"urgent\":false,\"releasedAt\":\"2026-12-25T00:00:00.000Z\",\"expiresAt\":\"2027-01-24T00:00:00.000Z\"}");
    internal static readonly byte[] BuildTooBigSig = Convert.FromHexString("0d820a9b07dfce8fa121281dfae34fbc0e7b62dd540ebb51d5f9321c0eb2fb32a63e4b5945d58d0bd90250162953fc0fbcb3bc700883635a5815766e778df101");

    // #626 follow-up 3: a newer manifest marked urgent (build 6), signed with its own test-only key (generated with Node
    // crypto; no secret here).
    internal const string UrgentKey = "9b7c75c639e4341f3dd27b115f6ed07afc73a15aba7c82be76b067109f8cb132";
    internal static readonly byte[] UrgentJson = System.Text.Encoding.UTF8.GetBytes("{\"schema\":1,\"platform\":\"windows\",\"keyId\":\"m2\",\"version\":\"0.2.6\",\"build\":6,\"url\":\"https://osratech.com/windows/OSRA-Kids-0.2.6-win-x64-signed.msi\",\"size\":123456,\"sha256\":\"cdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcd\",\"urgent\":true,\"releasedAt\":\"2026-12-26T00:00:00.000Z\",\"expiresAt\":\"2027-01-24T00:00:00.000Z\"}");
    internal static readonly byte[] UrgentSig = Convert.FromHexString("62399900178ade78e43e382babd84d0d17df7783e6193c71df242415095510acf79ea86c940611fac2ed486f809b523f9894853aa91a8fa3eb67cd8de1a1c908");
}
