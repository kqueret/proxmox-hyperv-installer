// Proxmox VE pour Hyper-V - lanceur sans console.
// Elevation demandee par le manifeste (requireAdministrator), puis lance
// ProxmoxInstaller.ps1 (meme dossier) via powershell.exe sans fenetre console.
using System;
using System.Diagnostics;
using System.IO;
using System.Linq;
using System.Reflection;
using System.Windows.Forms;

[assembly: AssemblyTitle("Proxmox VE pour Hyper-V - Installation")]
[assembly: AssemblyProduct("pvehv-installer")]
[assembly: AssemblyVersion("1.0.0.0")]

static class Launcher {
    [STAThread]
    static int Main(string[] args) {
        string dir = AppDomain.CurrentDomain.BaseDirectory;
        string script = Path.Combine(dir, "ProxmoxInstaller.ps1");
        if (!File.Exists(script)) {
            MessageBox.Show("ProxmoxInstaller.ps1 introuvable a cote du lanceur :\n" + dir,
                "Proxmox VE", MessageBoxButtons.OK, MessageBoxIcon.Error);
            return 1;
        }
        string ps = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.System),
            @"WindowsPowerShell\v1.0\powershell.exe");
        string extra = string.Join(" ", args.Select(Quote));
        var psi = new ProcessStartInfo(ps,
            "-NoProfile -NonInteractive -ExecutionPolicy Bypass -STA -WindowStyle Hidden -File " + Quote(script) + " " + extra) {
            UseShellExecute = false,
            CreateNoWindow = true,
            WorkingDirectory = dir
        };
        try {
            using (var p = Process.Start(psi)) { p.WaitForExit(); return p.ExitCode; }
        } catch (Exception e) {
            MessageBox.Show("Impossible de lancer PowerShell :\n" + e.Message,
                "Proxmox VE", MessageBoxButtons.OK, MessageBoxIcon.Error);
            return 1;
        }
    }

    static string Quote(string a) {
        if (a.Length > 0 && a.IndexOfAny(new[] { ' ', '\t', '"' }) < 0) return a;
        return "\"" + a.Replace("\\\"", "\\\\\"").Replace("\"", "\\\"") + "\"";
    }
}
