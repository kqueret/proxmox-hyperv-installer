// Proxmox VE for Hyper-V - self-contained installer (a single .exe).
//
// The scripts (src/) are embedded as "app/<path>" resources. At launch:
//   1. extracted to %LOCALAPPDATA%\ProxmoxHV\app\<version>-<fingerprint> (once; a stable
//      folder rather than %TEMP%, plain-text files);
//   2. ProxmoxInstaller.ps1 is run with powershell.exe:
//      - no argument: wizard, no console window;
//      - with arguments (-Configure, -Remove, -DryRun, -Unattended...): visible console.
// Elevation is requested by the manifest (requireAdministrator).
using System;
using System.Diagnostics;
using System.IO;
using System.Linq;
using System.Reflection;
using System.Security.Cryptography;
using System.Windows.Forms;

[assembly: AssemblyTitle("Proxmox VE for Hyper-V - Setup")]
[assembly: AssemblyProduct("ProxmoxHV Installer")]
[assembly: AssemblyDescription("Installs Proxmox VE in a Hyper-V VM from the official ISO")]
[assembly: AssemblyVersion(LauncherInfo.Version + ".0")]
[assembly: AssemblyFileVersion(LauncherInfo.Version + ".0")]
[assembly: AssemblyInformationalVersion(LauncherInfo.Version)]

static partial class LauncherInfo { }

static class Launcher {
    const string Prefix = "app/";

    [STAThread]
    static int Main(string[] args) {
        string dir;
        try { dir = Extract(); }
        catch (Exception e) { return Fail("Could not extract the files:\n" + e.Message); }

        string script = Path.Combine(dir, "ProxmoxInstaller.ps1");
        string ps = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.System),
            @"WindowsPowerShell\v1.0\powershell.exe");
        bool gui = args.Length == 0;
        string cmd = "-NoProfile -ExecutionPolicy Bypass -STA " + (gui ? "-WindowStyle Hidden " : "") +
            "-File " + Quote(script) + (gui ? "" : " " + string.Join(" ", args.Select(Quote)));
        var psi = new ProcessStartInfo(ps, cmd) { UseShellExecute = false, CreateNoWindow = gui, WorkingDirectory = dir };
        try {
            using (var p = Process.Start(psi)) { p.WaitForExit(); return p.ExitCode; }
        } catch (Exception e) { return Fail("Could not start PowerShell:\n" + e.Message); }
    }

    static string Extract() {
        var asm = Assembly.GetExecutingAssembly();
        var names = asm.GetManifestResourceNames().Where(n => n.StartsWith(Prefix)).OrderBy(n => n, StringComparer.Ordinal).ToArray();
        if (names.Length == 0) throw new InvalidOperationException("no embedded files");

        // Fingerprint of the embedded content: a rebuilt exe never reuses stale files.
        string hash;
        using (var sha = SHA256.Create()) {
            foreach (var n in names) {
                var nb = System.Text.Encoding.UTF8.GetBytes(n);
                sha.TransformBlock(nb, 0, nb.Length, null, 0);
                var data = Read(asm, n);
                sha.TransformBlock(data, 0, data.Length, null, 0);
            }
            sha.TransformFinalBlock(new byte[0], 0, 0);
            hash = BitConverter.ToString(sha.Hash, 0, 6).Replace("-", "").ToLowerInvariant();
        }
        string root = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), @"ProxmoxHV\app");
        string target = Path.Combine(root, LauncherInfo.Version + "-" + hash);
        if (File.Exists(Path.Combine(target, ".complete"))) return target;

        // Extract to a scratch folder, then rename: never a half-written app folder.
        string tmp = target + ".tmp" + Process.GetCurrentProcess().Id;
        if (Directory.Exists(tmp)) Directory.Delete(tmp, true);
        foreach (var n in names) {
            string rel = n.Substring(Prefix.Length).Replace('/', Path.DirectorySeparatorChar);
            string path = Path.Combine(tmp, rel);
            Directory.CreateDirectory(Path.GetDirectoryName(path));
            File.WriteAllBytes(path, Read(asm, n));
        }
        File.WriteAllText(Path.Combine(tmp, ".complete"), LauncherInfo.Version);
        if (Directory.Exists(target)) Directory.Delete(target, true);
        Directory.Move(tmp, target);
        return target;
    }

    static byte[] Read(Assembly asm, string name) {
        using (var s = asm.GetManifestResourceStream(name))
        using (var m = new MemoryStream()) { s.CopyTo(m); return m.ToArray(); }
    }

    static int Fail(string msg) {
        MessageBox.Show(msg, "Proxmox VE", MessageBoxButtons.OK, MessageBoxIcon.Error);
        return 1;
    }

    static string Quote(string a) {
        if (a.Length > 0 && a.IndexOfAny(new[] { ' ', '\t', '"' }) < 0) return a;
        return "\"" + a.Replace("\"", "\\\"") + "\"";
    }
}
