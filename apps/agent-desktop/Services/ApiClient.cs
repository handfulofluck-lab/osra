using System.Net.Http.Headers;
using System.Net.Http.Json;
using System.Text.Json;

namespace FamilyShield.Agent.Services;

/// <summary>Typed client for the FamilyShield backend API, authenticated with the device JWT.</summary>
// NOTE: unsealed with virtual POSTs so the tests can subclass a fake seam.
public class ApiClient
{
    private static readonly JsonSerializerOptions JsonOptions = new(JsonSerializerDefaults.Web);
    private readonly HttpClient _http;
    private readonly AgentConfig _config;

    /// <summary>
    /// Creates the client; attaches the Bearer token from <paramref name="config"/>.
    /// NOTE: env overrides are applied by <see cref="AgentConfig.Load"/>, not here.
    /// </summary>
    public ApiClient(HttpClient http, AgentConfig config)
    {
        _http = http;
        _config = config;
        if (!string.IsNullOrEmpty(config.DeviceJwt))
            _http.DefaultRequestHeaders.Authorization = new AuthenticationHeaderValue("Bearer", config.DeviceJwt);
        if (DesktopClientIdentity.Header is { } clientHeader)
        {
            _http.DefaultRequestHeaders.Remove("X-OSRA-Client");
            _http.DefaultRequestHeaders.TryAddWithoutValidation("X-OSRA-Client", clientHeader);
        }
    }

    /// <summary>POSTs a telemetry batch to /v1/devices/{deviceId}/telemetry; true on 2xx.</summary>
    internal virtual async Task<bool> PostTelemetry(string deviceId, TelemetryBatchDto payload, CancellationToken ct = default)
    {
        try
        {
            using var res = await _http.PostAsJsonAsync(
                $"/v1/devices/{Uri.EscapeDataString(deviceId)}/telemetry", payload, JsonOptions, ct);
            return res.IsSuccessStatusCode;
        }
        catch (Exception)
        {
            return false;
        }
    }

    /// <summary>POSTs a persisted activity event batch to /v1/devices/{deviceId}/activity (#4); true on 2xx.</summary>
    internal virtual async Task<bool> PostActivityEvents(string deviceId, ActivityEventBatchDto batch, CancellationToken ct = default)
    {
        try
        {
            using var res = await _http.PostAsJsonAsync(
                $"/v1/devices/{Uri.EscapeDataString(deviceId)}/activity", batch, JsonOptions, ct);
            return res.IsSuccessStatusCode;
        }
        catch (Exception)
        {
            return false;
        }
    }

    /// <summary>GETs the rule set for a child from /v1/rules/{childId}. A 428 is an answer too.</summary>
    public Task<DeviceRead<RuleSetDto>> GetRules(string childId, CancellationToken ct = default) =>
        Read<RuleSetDto>($"/v1/rules/{Uri.EscapeDataString(childId)}", ct);

    private async Task<DeviceRead<T>> Read<T>(string path, CancellationToken ct) where T : class
    {
        try
        {
            using var res = await _http.GetAsync(path, ct);
            if (res.IsSuccessStatusCode) return new(await res.Content.ReadFromJsonAsync<T>(JsonOptions, ct), null);
            var status = (int)res.StatusCode;
            return new(null, PausedAnswer.Parse(status, status == 428 ? await res.Content.ReadAsStringAsync(ct) : null));
        }
        catch (Exception)
        {
            return new(null, null);
        }
    }

    /// <summary>GETs the blocklist pack from /v1/blocklists; null when unavailable (failures tolerated).</summary>
    public async Task<BlocklistPackDto?> GetBlocklists(CancellationToken ct = default)
    {
        try
        {
            using var res = await _http.GetAsync("/v1/blocklists", ct);
            if (!res.IsSuccessStatusCode) return null;
            return await res.Content.ReadFromJsonAsync<BlocklistPackDto>(JsonOptions, ct);
        }
        catch (Exception)
        {
            return null;
        }
    }

    /// <summary>POSTs an alert to the HMAC-signed /v1/alerts/internal route; true on 2xx.</summary>
    public virtual async Task<bool> PostAlert(AlertDto alert, CancellationToken ct = default) =>
        (await PostSosAlert(alert, ct)).Kind == SosPostKind.delivered;

    /// <summary>
    /// POSTs an alert to the HMAC-signed /v1/alerts/internal route and answers what the server said
    /// (#2032): the HTTP status when there was an answer, null when the request never got one.
    /// </summary>
    public virtual async Task<SosPostResult> PostSosAlert(AlertDto alert, CancellationToken ct = default)
    {
        try
        {
            var body = JsonSerializer.SerializeToUtf8Bytes(alert, JsonOptions);
            using var content = new ByteArrayContent(body);
            content.Headers.ContentType = new MediaTypeHeaderValue("application/json");
            // The internal alert route requires the v2 signature headers (ADR-0014): timestamp +
            // nonce + HMAC over "ts.nonce.body". Signed with the paired per-device secret (BUG-001);
            // the INTERNAL_HMAC_SECRET env override is a dev-only fallback — the server will reject
            // it without a service caller header, by design.
            var secret = _config.HmacSecret ??
                (_config.AllowEnvironmentOverrides ? Environment.GetEnvironmentVariable("INTERNAL_HMAC_SECRET") : null);
            if (!string.IsNullOrEmpty(secret))
            {
                var (signature, timestamp, nonce) = InternalSigner.Sign(secret, body);
                content.Headers.Add(InternalSigner.SignatureHeader, signature);
                content.Headers.Add(InternalSigner.TimestampHeader, timestamp);
                content.Headers.Add(InternalSigner.NonceHeader, nonce);
            }
            using var res = await _http.PostAsync("/v1/alerts/internal", content, ct);
            return new SosPostResult((int)res.StatusCode);
        }
        catch (Exception)
        {
            return SosPostResult.NoAnswer;
        }
    }

    /// <summary>
    /// POSTs one fresh fix to the device location route (#2032, through the device JWT, the same route
    /// Android uses). The server (#2039) copies a newer position onto the open SOS; a failure here never
    /// fails the SOS. The position is never logged.
    /// </summary>
    internal virtual async Task<bool> PostLocationPing(SosFix fix, CancellationToken ct = default)
    {
        try
        {
            if (!double.IsFinite(fix.Lat) || !double.IsFinite(fix.Lng)) return false;
            var accuracy = fix.AccuracyM is { } a && double.IsFinite(a) && a >= 0 ? a : 0.0;
            var payload = new
            {
                lat = fix.Lat,
                lng = fix.Lng,
                accuracyM = accuracy,
                timestamp = fix.TakenAt.UtcDateTime.ToString("yyyy-MM-dd'T'HH:mm:ss.fff'Z'", System.Globalization.CultureInfo.InvariantCulture),
            };
            using var res = await _http.PostAsJsonAsync("/v1/location/ping", payload, JsonOptions, ct);
            return res.IsSuccessStatusCode;
        }
        catch (Exception)
        {
            return false;
        }
    }

    /// <summary>
    /// GETs pending commands from /v1/devices/{deviceId}/commands. <c>release=1</c> says that this build runs the safe
    /// commands inside a 428; without it the server keeps them waiting.
    /// </summary>
    public Task<DeviceRead<List<DeviceCommandDto>>> GetCommands(string deviceId, CancellationToken ct = default) =>
        Read<List<DeviceCommandDto>>($"/v1/devices/{Uri.EscapeDataString(deviceId)}/commands?ack=bonus_time&release=1", ct);

    internal async Task<bool> PostBonusReceipt(string deviceId, string commandId, bool applied, CancellationToken ct)
    {
        try
        {
            using var response = await _http.PostAsJsonAsync(
                $"/v1/devices/{Uri.EscapeDataString(deviceId)}/commands/{Uri.EscapeDataString(commandId)}/ack",
                new { status = applied ? "ok" : "failed" }, JsonOptions, ct);
            return response.IsSuccessStatusCode || response.StatusCode == System.Net.HttpStatusCode.NotFound;
        }
        catch (Exception) when (!ct.IsCancellationRequested)
        {
            return false;
        }
    }
}
