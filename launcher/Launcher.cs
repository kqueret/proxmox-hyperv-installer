// Proxmox VE pour Hyper-V - installeur autonome (un seul .exe).
//
// Les scripts (src/) sont embarques comme ressources "app/<chemin>". Au lancement :
//   1. extraction dans %LOCALAPPDATA%\ProxmoxHV\app\<version>-<empreinte> (une seule fois,
//      dossier stable plutot que %TEMP%, fichiers en clair) ;
//   2. lancement de ProxmoxInstaller.ps1 avec powershell.exe :
//      - sans argument : assistant graphique, aucune fenetre console ;
//      - avec arguments (-Remove, -DryRun, -Unattended...) : console visible.
// L'elevation est demandee par le manifeste (requireAdministrator).
using System;
using System.Diagnostics;
using System.IO;
using System.Linq;
using System.Reflection;
using System.Security.Cryptography;
using System.Windows.Forms;

[assembly: AssemblyTitle("Proxmox VE pour Hyper-V - Installation")]
[assembly: AssemblyProduct("ProxmoxHV Installer")]
[assembly: AssemblyDescription("Installe Proxmox VE dans une VM Hyper-V a partir de l'ISO officielle")]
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
        catch (Exception e) { return Fail("Extraction des fichiers impossible :\n" + e.Message); }

        string script = Path.Combine(dir, "ProxmoxInstaller.ps1");
        string ps = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.System),
            @"WindowsPowerShell\v1.0\powershell.exe");
        bool gui = args.Length == 0;
        string cmd = "-NoProfile -ExecutionPolicy Bypass -STA " + (gui ? "-WindowStyle Hidden " : "") +
            "-File " + Quote(script) + (gui ? "" : " " + string.Join(" ", args.Select(Quote)));
        var psi = new ProcessStartInfo(ps, cmd) { UseShellExecute = false, CreateNoWindow = gui, WorkingDirectory = dir };
        try {
            using (var p = Process.Start(psi)) { p.WaitForExit(); return p.ExitCode; }
        } catch (Exception e) { return Fail("Impossible de lancer PowerShell :\n" + e.Message); }
    }

    static string Extract() {
        var asm = Assembly.GetExecutingAssembly();
        var names = asm.GetManifestResourceNames().Where(n => n.StartsWith(Prefix)).OrderBy(n => n, StringComparer.Ordinal).ToArray();
        if (names.Length == 0) throw new InvalidOperationException("aucun fichier embarque");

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
