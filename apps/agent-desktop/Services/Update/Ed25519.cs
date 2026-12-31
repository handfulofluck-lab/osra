using System.Numerics;
using System.Security.Cryptography;

namespace FamilyShield.Agent.Services.Update;

/// <summary>
/// Ed25519 signature verification (RFC 8032 §5.1.7) in managed code. #626 / ADR-0041 D4 needs it to trust the
/// update manifest; .NET 8 has no Ed25519 and the Windows build adds no package for it (lead, 2026-12-25).
/// Verification only — nothing here signs.
/// </summary>
public static class Ed25519
{
    private const int KeyBytes = 32;
    private const int SignatureBytes = 64;

    private static readonly BigInteger P = (BigInteger.One << 255) - 19;
    private static readonly BigInteger L = (BigInteger.One << 252) + BigInteger.Parse("27742317777372353535851937790883648493");
    private static readonly BigInteger D = Mod(-121665 * Inv(121666));
    private static readonly BigInteger TwoD = Mod(2 * D);
    private static readonly BigInteger SqrtMinusOne = BigInteger.ModPow(2, (P - 1) / 4, P);

    /// <summary>The base point B, y = 4/5 and the even x.</summary>
    private static readonly Point Base = BasePoint();

    /// <summary>True only for a valid signature of <paramref name="message"/> by <paramref name="publicKey"/>.</summary>
    public static bool Verify(ReadOnlySpan<byte> message, ReadOnlySpan<byte> signature, ReadOnlySpan<byte> publicKey)
    {
        if (signature.Length != SignatureBytes || publicKey.Length != KeyBytes) return false;

        var rBytes = signature[..KeyBytes];
        var sBytes = signature[KeyBytes..];
        var s = FromLittleEndian(sBytes);
        if (s >= L) return false;

        if (!TryDecodePoint(publicKey, out var a)) return false;
        if (!TryDecodePoint(rBytes, out var r)) return false;

        var k = FromLittleEndian(SHA512.HashData(Concat(rBytes, publicKey, message))) % L;

        // [S]B = R + [k]A, compared as encoded points after normalising Z.
        var left = Multiply(Base, s);
        var right = Add(r, Multiply(a, k));
        return Encode(left).AsSpan().SequenceEqual(Encode(right));
    }

    private static Point BasePoint()
    {
        var y = Mod(4 * Inv(5));
        var x = RecoverX(y, 0) ?? throw new InvalidOperationException("Ed25519 base point is not on the curve.");
        return new Point(x, y, BigInteger.One, Mod(x * y));
    }

    private static bool TryDecodePoint(ReadOnlySpan<byte> encoded, out Point point)
    {
        point = default;
        var bytes = encoded.ToArray();
        var sign = (bytes[31] >> 7) & 1;
        bytes[31] &= 0x7F;
        var y = FromLittleEndian(bytes);
        if (y >= P) return false;
        var x = RecoverX(y, sign);
        if (x is null) return false;
        point = new Point(x.Value, y, BigInteger.One, Mod(x.Value * y));
        return true;
    }

    /// <summary>x from x² = (y² − 1) / (d·y² + 1), with the parity the sign bit asks for. Nil when y is not on the curve.</summary>
    private static BigInteger? RecoverX(BigInteger y, int sign)
    {
        var y2 = Mod(y * y);
        var u = Mod(y2 - 1);
        var v = Mod(D * y2 + 1);
        if (v.IsZero) return null;
        var x2 = Mod(u * Inv(v));
        var x = BigInteger.ModPow(x2, (P + 3) / 8, P);
        if (!Mod(x * x - x2).IsZero) x = Mod(x * SqrtMinusOne);
        if (!Mod(x * x - x2).IsZero) return null;
        if (x.IsZero) return sign == 0 ? x : null;
        if (!x.IsEven == (sign == 0)) x = P - x;
        return x;
    }

    private static Point Add(Point p1, Point p2)
    {
        var a = Mod((p1.Y - p1.X) * (p2.Y - p2.X));
        var b = Mod((p1.Y + p1.X) * (p2.Y + p2.X));
        var c = Mod(p1.T * TwoD * p2.T);
        var d = Mod(2 * p1.Z * p2.Z);
        var e = Mod(b - a);
        var f = Mod(d - c);
        var g = Mod(d + c);
        var h = Mod(b + a);
        return new Point(Mod(e * f), Mod(g * h), Mod(f * g), Mod(e * h));
    }

    private static Point Double(Point p)
    {
        var a = Mod(p.X * p.X);
        var b = Mod(p.Y * p.Y);
        var c = Mod(2 * p.Z * p.Z);
        var h = Mod(a + b);
        var xy = p.X + p.Y;
        var e = Mod(h - xy * xy);
        var g = Mod(a - b);
        var f = Mod(c + g);
        return new Point(Mod(e * f), Mod(g * h), Mod(f * g), Mod(e * h));
    }

    private static Point Multiply(Point point, BigInteger scalar)
    {
        var result = new Point(BigInteger.Zero, BigInteger.One, BigInteger.One, BigInteger.Zero);
        var addend = point;
        var remaining = scalar;
        while (remaining > 0)
        {
            if (!remaining.IsEven) result = Add(result, addend);
            addend = Double(addend);
            remaining >>= 1;
        }
        return result;
    }

    private static byte[] Encode(Point point)
    {
        var zInverse = Inv(point.Z);
        var x = Mod(point.X * zInverse);
        var y = Mod(point.Y * zInverse);
        var bytes = ToLittleEndian(y, KeyBytes);
        if (!x.IsEven) bytes[31] |= 0x80;
        return bytes;
    }

    private static BigInteger Mod(BigInteger value)
    {
        var result = value % P;
        return result.Sign < 0 ? result + P : result;
    }

    private static BigInteger Inv(BigInteger value) => BigInteger.ModPow(Mod(value), P - 2, P);

    private static BigInteger FromLittleEndian(ReadOnlySpan<byte> bytes)
    {
        var buffer = new byte[bytes.Length + 1];
        bytes.CopyTo(buffer);
        return new BigInteger(buffer, isUnsigned: true, isBigEndian: false);
    }

    private static byte[] ToLittleEndian(BigInteger value, int length)
    {
        var bytes = new byte[length];
        value.ToByteArray(isUnsigned: true, isBigEndian: false).AsSpan().CopyTo(bytes);
        return bytes;
    }

    private static byte[] Concat(ReadOnlySpan<byte> a, ReadOnlySpan<byte> b, ReadOnlySpan<byte> c)
    {
        var buffer = new byte[a.Length + b.Length + c.Length];
        a.CopyTo(buffer);
        b.CopyTo(buffer.AsSpan(a.Length));
        c.CopyTo(buffer.AsSpan(a.Length + b.Length));
        return buffer;
    }

    private readonly record struct Point(BigInteger X, BigInteger Y, BigInteger Z, BigInteger T);
}
