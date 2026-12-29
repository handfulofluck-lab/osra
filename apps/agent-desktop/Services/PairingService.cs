using System.Net;
using System.Net.Http.Json;
using System.Text.Json;
using System.Text.Json.Serialization;

namespace FamilyShield.Agent.Services;

/// <summary>
/// First-run pairing (§14.1/§14.3): claims a parent-issued 6-digit code against
/// POST {apiBase}/v1/devices/pair/claim, waits for the parent to allow this PC, and produces the
/// persisted agent identity.
/// </summary>
public static class PairingService
{
    private static readonly JsonSerializerOptions JsonOptions = new(JsonSerializerDefaults.Web);

    /// <summary>One poll every two seconds: the server's poll bucket is 60 a minute per address.</summary>
    internal static readonly TimeSpan PollInterval = TimeSpan.FromSeconds(2);

    /// <summary>A code lives 600 s, so a claim cannot outlive it; this bounds the wait if the server never says.</summary>
    internal const int MaxPolls = 330;

    /// <summary>The limit the service puts on each claim and poll request (lead 8183349078): 30 seconds, not left empty.</summary>
    public static readonly TimeSpan DefaultRequestLimit = TimeSpan.FromSeconds(30);

    /// <summary>
    /// Claims <paramref name="code"/> at <paramref name="apiBase"/>, then waits for the parent's decision
    /// (plan 2.7: the parent approves each new device). The claim answers 202 with a claim id and a poll
    /// secret; <paramref name="onWaiting"/> runs then, and the device token arrives on the poll after the
    /// parent taps Allow, mapped to a new <see cref="AgentConfig"/> (not yet persisted).
    /// <paramref name="parentPin"/> is the per-install PIN the parent enters (or is shown once) at pairing;
    /// a claim without a well-formed PIN is rejected, because an agent with no PIN refuses to arm
    /// lock/bedtime/screen-time. Returns null when the code is unknown;
    /// throws <see cref="PairingRefusedException"/> with the reason for a code already in use, a Deny or
    /// an expiry; network errors on the claim, and an answer that
    /// this version can't use, propagate to the caller. Each request is bounded by <paramref name="requestLimit"/>
    /// when one is given (#2328: no answer in time is reported as unreachable, not as a failed pairing).
    /// </summary>
    public static async Task<AgentConfig?> ClaimAsync(
        string apiBase,
        string code,
        string platform = "windows",
        string? parentPin = null,
        Action? onWaiting = null,
        CancellationToken ct = default,
        HttpMessageHandler? handler = null,
        Func<TimeSpan, CancellationToken, Task>? delay = null,
        IAccountIdentity? account = null,
        TimeSpan? requestLimit = null)
    {
        var baseUrl = (apiBase ?? string.Empty).Trim().TrimEnd('/');
        var pin = ParentPinPolicy.Validate(parentPin) is null ? ParentPinPolicy.Normalize(parentPin) : null;
        var typedCode = (code ?? string.Empty).Trim();
        if (baseUrl.Length == 0 || typedCode.Length == 0 || pin is null) return null;
        // Every caller goes through here, so the code is normalised once (#771): the server accepts
        // ^\d{6}$ only and would refuse ١٢٣٤٥٦ as typed.
        var claimCode = ParentPinPolicy.NormalizeDigits(typedCode);

        Uri baseUri;
        try
        {
            baseUri = new Uri(baseUrl);
        }
        catch (UriFormatException)
        {
            return null;
        }

        using var http = handler is null ? new HttpClient() : new HttpClient(handler, disposeHandler: false);
        http.BaseAddress = baseUri;
        if (DesktopClientIdentity.Header is { } clientHeader)
            http.DefaultRequestHeaders.TryAddWithoutValidation("X-OSRA-Client", clientHeader);
        var capabilities = DesktopCapabilities.Create(account ?? new WindowsAccountIdentity(),
            new RuntimeFacts(HasParentPin: true, TrayConnected: false, ProcessBlocking: true, WebFiltering: true));
        using var claimLimit = RequestLimit(requestLimit, ct, out var claimToken);
        using var res = await http.PostAsJsonAsync("/v1/devices/pair/claim", new
        {
            code = claimCode,
            platform = string.IsNullOrWhiteSpace(platform) ? "windows" : platform.Trim(),
            model = Environment.MachineName,
            osVersion = Environment.OSVersion.VersionString,
            capabilities,
        }, JsonOptions, claimToken);

        switch ((int)res.StatusCode)
        {
            case 202:
                break;
            case 409:
                throw new PairingRefusedException(PairingStatus.code_in_use);
            case 428:
                throw new PairingRefusedException(PairingStatus.consent_required);
            case 400 or 404:
                // NOTE: an unknown or expired code is 404 (invalid_or_expired_code); we don't parse the body.
                return null;
            default:
                throw Unexpected(res);
        }

        var ticket = await res.Content.ReadFromJsonAsync<ClaimTicket>(JsonOptions, claimToken);
        if (ticket is null || string.IsNullOrEmpty(ticket.ClaimId) || string.IsNullOrEmpty(ticket.PollSecret))
            throw new InvalidDataException("The server's answer to the claim has no claim id or no poll secret.");
        onWaiting?.Invoke();

        var wait = delay ?? Task.Delay;
        for (var attempt = 0; attempt < MaxPolls; attempt++)
        {
            if (attempt > 0) await wait(PollInterval, ct);
            using var pollLimit = RequestLimit(requestLimit, ct, out var pollToken);
            HttpResponseMessage poll;
            try
            {
                poll = await http.PostAsJsonAsync($"/v1/devices/pair/claims/{Uri.EscapeDataString(ticket.ClaimId)}/poll",
                    new { pollSecret = ticket.PollSecret }, JsonOptions, pollToken);
            }
            catch (HttpRequestException)
            {
                // A missed poll, not an answer: the parent may still be deciding.
                continue;
            }

            using (poll)
            {
                switch ((int)poll.StatusCode)
                {
                    case 202:
                        continue;
                    case 201:
                        return await ToConfig(poll, baseUrl, pin, pollToken);
                    case 410:
                        throw new PairingRefusedException(PairingStatus.declined);
                    case 404:
                        throw new PairingRefusedException(PairingStatus.expired);
                    case 428:
                        throw new PairingRefusedException(PairingStatus.consent_required);
                    case >= 500:
                        // Missed too: the parent may still be deciding.
                        continue;
                    default:
                        throw Unexpected(poll);
                }
            }
        }

        throw new PairingRefusedException(PairingStatus.expired);
    }

    /// <summary>A fault on the server counts as no connection. Any other status is one that this version doesn't know.</summary>
    private static Exception Unexpected(HttpResponseMessage answer)
    {
        var text = $"The server answered {(int)answer.StatusCode} while pairing.";
        return (int)answer.StatusCode >= 500 ? new HttpRequestException(text) : new InvalidOperationException(text);
    }

    /// <summary>Bounds one request by <paramref name="requestLimit"/> when given; no limit leaves the client's own timeout.</summary>
    private static CancellationTokenSource? RequestLimit(TimeSpan? requestLimit, CancellationToken ct, out CancellationToken token)
    {
        if (requestLimit is not { } limit)
        {
            token = ct;
            return null;
        }
        var source = CancellationTokenSource.CreateLinkedTokenSource(ct);
        source.CancelAfter(limit);
        token = source.Token;
        return source;
    }

    private static async Task<AgentConfig?> ToConfig(HttpResponseMessage res, string baseUrl, string pin, CancellationToken ct)
    {
        var payload = await res.Content.ReadFromJsonAsync<ClaimResponse>(JsonOptions, ct);
        if (payload is null || string.IsNullOrEmpty(payload.Token) ||
            string.IsNullOrEmpty(payload.DeviceId) || string.IsNullOrEmpty(payload.ChildId))
            throw new InvalidDataException("The server's answer has no token, no device or no child.");

        return new AgentConfig
        {
            ApiBase = baseUrl,
            DeviceJwt = payload.Token,
            DeviceId = payload.DeviceId,
            LocalEnrollmentId = Guid.NewGuid().ToString(),
            ChildId = payload.ChildId,
            HmacSecret = payload.HmacSecret,
            ParentPin = ParentPinPolicy.Hash(pin),
        };
    }

    /// <summary>The claim's 202 answer: what this PC polls with while the parent decides.</summary>
    private sealed class ClaimTicket
    {
        [JsonPropertyName("claimId")] public string? ClaimId { get; set; }

        [JsonPropertyName("pollSecret")] public string? PollSecret { get; set; }
    }

    /// <summary>The poll's 201 answer after Allow (the body the claim itself used to return).</summary>
    private sealed class ClaimResponse
    {
        [JsonPropertyName("token")] public string? Token { get; set; }

        [JsonPropertyName("childId")] public string? ChildId { get; set; }

        /// <summary>Shared HMAC secret for signing /internal agent calls (BUG-001).</summary>
        [JsonPropertyName("hmacSecret")] public string? HmacSecret { get; set; }

        // NOTE: §14.1 returns { device, token, childId, familyId }; `device` is the created device row
        // (an object with `id`, matching POST /v1/devices/register). A bare JSON string is also accepted.
        [JsonPropertyName("device")] public JsonElement Device { get; set; }

        public string? DeviceId => Device.ValueKind switch
        {
            JsonValueKind.String => Device.GetString(),
            JsonValueKind.Object => Device.TryGetProperty("id", out var id) ? id.GetString() : null,
            _ => null,
        };
    }
}

/// <summary>A pairing that ended for a reason the person can act on. The tray turns the reason into words.</summary>
public sealed class PairingRefusedException(PairingStatus reason) : Exception($"Pairing refused: {reason}")
{
    public PairingStatus Reason { get; } = reason;
}
