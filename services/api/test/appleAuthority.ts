import { generateKeyPairSync, sign, type KeyObject } from "node:crypto";
// @ts-expect-error jsrsasign ships no types to this package.
import rs from "jsrsasign";

type Row = Record<string, unknown>;

/** A self-made certificate chain in Apple's shape, so tests sign what Apple's own verifier then checks. */
interface Party { name: string; key: KeyObject; pub: KeyObject }
const party = (name: string): Party => {
  const { privateKey, publicKey } = generateKeyPairSync("ec", { namedCurve: "P-256" });
  return { name, key: privateKey, pub: publicKey };
};
const pem = (key: KeyObject, type: "pkcs8" | "spki") => key.export({ type, format: "pem" } as never) as string;

let serial = 1;
function certificate(subject: Party, issuer: Party, options: { ca: boolean; marker?: string }): Buffer {
  const cert = new rs.KJUR.asn1.x509.Certificate({
    version: 3,
    serial: { int: serial++ },
    issuer: { str: `/CN=${issuer.name}` },
    subject: { str: `/CN=${subject.name}` },
    notbefore: "20200101000000Z",
    notafter: "20400101000000Z",
    sbjpubkey: pem(subject.pub, "spki"),
    ext: [
      { extname: "basicConstraints", cA: options.ca, critical: true },
      ...(options.marker ? [{ extname: options.marker, extn: "0500" }] : []),
    ],
    sigalg: "SHA256withECDSA",
    cakey: pem(issuer.key, "pkcs8"),
  });
  return Buffer.from(cert.getEncodedHex(), "hex");
}

/** Apple's shape: root, an intermediate and a leaf carrying Apple's marker extensions, and a signer. */
export function authority() {
  const root = party("Test Root");
  const middle = party("Test Intermediate");
  const leaf = party("Test Leaf");
  const rootDer = certificate(root, root, { ca: true });
  const x5c = [
    certificate(leaf, middle, { ca: false, marker: "1.2.840.113635.100.6.11.1" }),
    certificate(middle, root, { ca: true, marker: "1.2.840.113635.100.6.2.1" }),
    rootDer,
  ].map((der) => der.toString("base64"));
  const encode = (value: unknown) => Buffer.from(JSON.stringify(value)).toString("base64url");
  return {
    rootDer,
    sign(payload: Row): string {
      const unsigned = `${encode({ alg: "ES256", x5c })}.${encode(payload)}`;
      return `${unsigned}.${sign("sha256", Buffer.from(unsigned), { key: leaf.key, dsaEncoding: "ieee-p1363" }).toString("base64url")}`;
    },
  };
}
