#nullable enable
using System;
using System.IO;

namespace OSRA.WayOut
{
    /// <summary>What Windows' list of services says about ours.</summary>
    internal sealed class ServiceEntry
    {
        public string Command = "";
        public string Account = "";
        public bool SwitchedOff;
    }

    internal enum ServiceStart { Started, TryAgain, CannotStart }

    internal interface IWindowsServiceEntry
    {
        /// <summary>Null when Windows has no such service.</summary>
        ServiceEntry? Read();

        bool FileExists(string path);

        /// <summary>Services don't start in Windows' safe mode.</summary>
        bool SafeMode();

        bool Stopped();

        void SwitchOn();

        ServiceStart Start();

        /// <summary>True when our service has answered, on its own pipe, and it was checked who answers before anything was read.</summary>
        bool Answers(string program);
    }

    internal enum CanRun { Yes, No, NotKnownInSafeMode }

    /// <summary>
    /// #624: can OSRA's service run? A service that somebody stopped or switched off can run, so that is tried here. The later
    /// question for the parent PIN depends on this: no PIN is asked only where nobody could check it.
    /// </summary>
    internal static class ServiceCheck
    {
        internal static readonly TimeSpan Longest = TimeSpan.FromSeconds(60);
        private static readonly TimeSpan BetweenLooks = TimeSpan.FromSeconds(1);

        public static CanRun Ask(string folder, IWindowsServiceEntry service, Func<TimeSpan> clock, Action<TimeSpan> wait, Action<string> log)
        {
            var program = Path.Combine(folder, "OSRA.Service.exe");
            var entry = service.Read();
            if (entry == null)
            {
                log("Windows has no OSRA service.");
                return CanRun.No;
            }
            // Otherwise this would start a stranger's program with the system's rights.
            if (!IsOurs(entry, program))
            {
                log("The entry of the OSRA service names another program or another account. It is not started.");
                return CanRun.No;
            }
            if (service.SafeMode())
            {
                log("Windows is in safe mode, where services don't start. Start Windows normally first.");
                return CanRun.NotKnownInSafeMode;
            }
            if (!service.FileExists(program))
            {
                log("The program of the OSRA service is missing.");
                return CanRun.No;
            }
            if (entry.SwitchedOff)
            {
                log("The OSRA service was switched off. It is switched on again.");
                service.SwitchOn();
            }
            for (var began = clock(); ;)
            {
                if (service.Stopped())
                {
                    if (service.Start() == ServiceStart.CannotStart)
                    {
                        log("Windows can't start the program of the OSRA service.");
                        return CanRun.No;
                    }
                }
                else if (service.Answers(program))
                {
                    log("The OSRA service runs and answers.");
                    return CanRun.Yes;
                }
                if (clock() - began >= Longest)
                {
                    log("The OSRA service did not answer in 60 seconds.");
                    return CanRun.No;
                }
                wait(BetweenLooks);
            }
        }

        /// <summary>Exactly our program, without anything behind it, and in the account that the installer chose.</summary>
        internal static bool IsOurs(ServiceEntry entry, string program)
        {
            var command = entry.Command.Trim();
            if (command.Length > 2 && command[0] == '"' && command.IndexOf('"', 1) == command.Length - 1)
                command = command.Substring(1, command.Length - 2);
            return string.Equals(command, program, StringComparison.OrdinalIgnoreCase)
                && string.Equals(entry.Account, "LocalSystem", StringComparison.OrdinalIgnoreCase);
        }
    }
}
