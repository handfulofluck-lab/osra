/**
 * The host name a TLS client asks for, read from its first message (RFC 8446 §4.1.2, RFC 6066 §3).
 * `null` when the bytes are not a TLS greeting with exactly one name. `"incomplete"` until enough has arrived.
 */
export function clientHelloServerName(bytes: Buffer): string | null | "incomplete" {
  // The greeting may span several records: join their payloads first.
  const parts: Buffer[] = [];
  let have = 0;
  let need = 4;
  for (let at = 0; have < need; ) {
    if (bytes.length < at + 5) return at === 0 && bytes.length > 0 && bytes[0] !== 0x16 ? null : "incomplete";
    const length = bytes.readUInt16BE(at + 3);
    if (bytes[at] !== 0x16 || bytes[at + 1] !== 3 || length === 0 || length > 16_384) return null;
    if (bytes.length < at + 5 + length) return "incomplete";
    parts.push(bytes.subarray(at + 5, at + 5 + length));
    have += length;
    at += 5 + length;
    const start = Buffer.concat(parts);
    if (start.length >= 4) {
      if (start[0] !== 1) return null;
      need = 4 + start.readUIntBE(1, 3);
      if (need > 65_536) return null;
    }
  }
  try {
    return readName(Buffer.concat(parts).subarray(4, need));
  } catch {
    return null; // a length that points outside the message
  }
}

function readName(hello: Buffer): string | null {
  let at = 2 + 32; // version, random
  at += 1 + hello.readUInt8(at); // session id
  at += 2 + hello.readUInt16BE(at); // cipher suites
  at += 1 + hello.readUInt8(at); // compression methods
  const end = at + 2 + hello.readUInt16BE(at);
  if (end !== hello.length) return null;
  let name: string | null = null;
  for (at += 2; at < end; ) {
    const type = hello.readUInt16BE(at);
    const length = hello.readUInt16BE(at + 2);
    const body = hello.subarray(at + 4, at + 4 + length);
    if (body.length !== length) return null;
    at += 4 + length;
    if (type === 0xfe0d) return null; // an encrypted greeting hides the real name behind this one
    if (type !== 0) continue;
    if (name !== null || body.readUInt16BE(0) !== length - 2 || body[2] !== 0 || body.readUInt16BE(3) !== length - 5) return null;
    name = body.subarray(5).toString("latin1");
  }
  return name;
}
