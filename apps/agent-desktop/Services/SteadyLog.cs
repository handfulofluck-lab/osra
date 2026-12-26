using System.Collections.Concurrent;
using Microsoft.Extensions.DependencyInjection.Extensions;
using Microsoft.Extensions.Logging.EventLog;
using Microsoft.Extensions.Options;

namespace FamilyShield.Agent.Services;

/// <summary>
/// Windows' event log can refuse an entry or take long over it, and .NET passes that on to whoever wrote the entry. Here an
/// entry waits in a short queue and one thread writes it, so nobody waits for it and nobody gets its error. What is lost is
/// counted, and the next entry that Windows takes is followed by that number. While the log hangs for good, nothing is written
/// any more, so nobody can read the number either. After a refused entry the next one is tried at once, on purpose: a refusal
/// is quick, and nobody waits for this thread.
/// </summary>
[ProviderAlias("EventLog")]
public sealed class SteadyLog : ILoggerProvider
{
    internal const int Room = 200;
    private static readonly TimeSpan LastWords = TimeSpan.FromSeconds(2);

    private readonly ILoggerProvider _log;
    private readonly ILogger _own;
    private readonly BlockingCollection<(ILogger Log, LogLevel Level, EventId Id, string Text, Exception? Error)> _waiting = new(Room);
    private readonly Thread _writer;
    private int _lost;
    private int _disposed;

    internal SteadyLog(ILoggerProvider log)
    {
        _log = log;
        _own = log.CreateLogger(typeof(SteadyLog).FullName!);
        _writer = new Thread(Write) { IsBackground = true, Name = "OSRA log" };
        _writer.Start();
    }

    /// <summary>For every host of OSRA, as the last call before it is built.</summary>
    public static void Use(IServiceCollection services)
    {
        var before = services.Where(service => service.ServiceType == typeof(ILoggerProvider) &&
            service.ImplementationType == typeof(EventLogLoggerProvider)).ToList();
        if (before.Count == 0) return;
        foreach (var service in before) services.Remove(service);
        services.TryAddEnumerable(ServiceDescriptor.Singleton<ILoggerProvider, SteadyLog>(provider =>
            new SteadyLog(new EventLogLoggerProvider(provider.GetRequiredService<IOptions<EventLogSettings>>()))));
        // .NET's own rule for the event log names the class that was taken out: only warnings and worse go there.
        services.AddLogging(logging => logging.AddFilter<SteadyLog>(level => level >= LogLevel.Warning));
    }

    public ILogger CreateLogger(string categoryName) => new Entry(this, _log.CreateLogger(categoryName));

    /// <summary>
    /// Gives the last entries a moment. A log that hangs doesn't hold up the end. The thread that writes also closes Windows'
    /// log, when it has written its last entry, so it is never closed during a write and never left open after one.
    /// </summary>
    public void Dispose()
    {
        if (Interlocked.Exchange(ref _disposed, 1) != 0) return;
        _waiting.CompleteAdding();
        _writer.Join(LastWords);
    }

    private void Write()
    {
        try
        {
            WriteAll();
        }
        finally
        {
            try
            {
                _log.Dispose();
            }
            catch (Exception)
            {
                // An error on this thread would end the whole program.
            }
        }
    }

    private void WriteAll()
    {
        foreach (var entry in _waiting.GetConsumingEnumerable())
        {
            try
            {
                entry.Log.Log(entry.Level, entry.Id, entry.Text, entry.Error, static (text, _) => text);
            }
            catch (Exception)
            {
                Interlocked.Increment(ref _lost);
                continue;
            }
            var lost = Interlocked.Exchange(ref _lost, 0);
            if (lost == 0) continue;
            try
            {
                _own.LogWarning("Log entries that could not be written before this one: {Lost}", lost);
            }
            catch (Exception)
            {
                Interlocked.Add(ref _lost, lost);
            }
        }
    }

    private sealed class Entry(SteadyLog owner, ILogger log) : ILogger
    {
        public IDisposable? BeginScope<TState>(TState state) where TState : notnull => null;

        public bool IsEnabled(LogLevel logLevel) => logLevel != LogLevel.None;

        public void Log<TState>(LogLevel logLevel, EventId eventId, TState state, Exception? exception,
            Func<TState, Exception?, string> formatter)
        {
            if (!IsEnabled(logLevel)) return;
            try
            {
                if (owner._waiting.TryAdd((log, logLevel, eventId, formatter(state, exception), exception))) return;
            }
            catch (Exception)
            {
                // The text could not be made, or the program is ending.
            }
            Interlocked.Increment(ref owner._lost);
        }
    }
}
