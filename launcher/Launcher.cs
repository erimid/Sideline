// Sideline.exe: a tiny launcher so Sideline can be installed, pinned and started like any other app.
// It starts Sideline.ps1 (next to this exe) in Windows PowerShell with no console window, and passes
// along any arguments, such as -Minimized. Build with the .NET Framework compiler that ships with Windows:
//   csc /target:winexe /win32icon:assets\sideline.ico /out:Sideline.exe launcher\Launcher.cs
using System;
using System.Diagnostics;
using System.IO;
using System.Reflection;
using System.Text;
using System.Windows.Forms;

[assembly: AssemblyTitle("Sideline")]
[assembly: AssemblyProduct("Sideline")]
[assembly: AssemblyDescription("Close background apps for local AI and gaming, then bring them back")]

static class Launcher
{
    [STAThread]
    static int Main(string[] args)
    {
        string exe = Assembly.GetExecutingAssembly().Location;
        string dir = Path.GetDirectoryName(exe);
        string script = Path.Combine(dir, "Sideline.ps1");

        if (!File.Exists(script))
        {
            MessageBox.Show("Sideline.ps1 is missing from:\n" + dir + "\n\nReinstall Sideline to fix this.",
                "Sideline", MessageBoxButtons.OK, MessageBoxIcon.Error);
            return 1;
        }

        string windir = Environment.GetEnvironmentVariable("WINDIR") ?? @"C:\Windows";
        string powershell = Path.Combine(windir, @"System32\WindowsPowerShell\v1.0\powershell.exe");

        var cmd = new StringBuilder("-NoProfile -STA -ExecutionPolicy Bypass -WindowStyle Hidden -File ");
        cmd.Append(Quote(script));
        foreach (string a in args) cmd.Append(' ').Append(Quote(a));

        var psi = new ProcessStartInfo(powershell, cmd.ToString())
        {
            UseShellExecute = false,
            CreateNoWindow = true,
            WorkingDirectory = dir
        };
        // Lets the script point shortcuts and "Run as admin" at this exe instead of at powershell.exe
        psi.EnvironmentVariables["SIDELINE_LAUNCHER"] = exe;

        try
        {
            Process.Start(psi);
            return 0;
        }
        catch (Exception ex)
        {
            MessageBox.Show("Sideline couldn't start Windows PowerShell:\n\n" + ex.Message,
                "Sideline", MessageBoxButtons.OK, MessageBoxIcon.Error);
            return 1;
        }
    }

    // Quote one argument the way Windows command lines expect
    static string Quote(string s)
    {
        if (s.Length > 0 && s.IndexOfAny(new[] { ' ', '\t', '"' }) < 0) return s;
        var sb = new StringBuilder("\"");
        int slashes = 0;
        foreach (char c in s)
        {
            if (c == '\\') { slashes++; continue; }
            if (c == '"') { sb.Append('\\', slashes * 2 + 1); }
            else { sb.Append('\\', slashes); }
            slashes = 0;
            sb.Append(c);
        }
        sb.Append('\\', slashes * 2).Append('"');
        return sb.ToString();
    }
}
