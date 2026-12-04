using System;
using System.Diagnostics;
using System.IO;
using System.Reflection;
using System.Text;
using System.Windows.Forms;

internal static class Launcher
{
    [STAThread]
    private static int Main(string[] args)
    {
        bool selfTest = args.Length == 1 && String.Equals(args[0], "-SelfTest", StringComparison.OrdinalIgnoreCase);
        try
        {
            if (args.Length == 1 && String.Equals(args[0], "-Guide", StringComparison.OrdinalIgnoreCase))
            {
                Application.EnableVisualStyles();
                using (var reader = new StreamReader(Resource("guide"), Encoding.UTF8))
                using (var form = new Form { Text = "D2SteamFix 사용법", Width = 740, Height = 600 })
                {
                    var box = new TextBox
                    {
                        Multiline = true,
                        ReadOnly = true,
                        Dock = DockStyle.Fill,
                        ScrollBars = ScrollBars.Vertical,
                        Text = reader.ReadToEnd()
                    };
                    form.Controls.Add(box);
                    form.Shown += delegate
                    {
                        box.SelectionStart = 0;
                        box.SelectionLength = 0;
                    };
                    Application.Run(form);
                }
                return 0;
            }
            if (args.Length != 0 && !selfTest) return 2;
            string system = Environment.GetFolderPath(Environment.SpecialFolder.System);
            string dir = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),
                "D2SteamFixHelper", "runtime", "run-" + Guid.NewGuid().ToString("N"));
            Directory.CreateDirectory(dir);
            string script = Path.Combine(dir, "D2SteamFixHelper.ps1");
            try
            {
                using (var source = Resource("helper"))
                using (var output = new FileStream(script, FileMode.CreateNew, FileAccess.Write, FileShare.None))
                    source.CopyTo(output);
                var info = new ProcessStartInfo {
                    FileName = Path.Combine(system, @"WindowsPowerShell\v1.0\powershell.exe"),
                    Arguments = "-NoLogo -NoProfile -STA -ExecutionPolicy Bypass -File \"" + script + "\"" + (selfTest ? " -SelfTest" : ""),
                    WorkingDirectory = system, UseShellExecute = false, CreateNoWindow = true
                };
                using (var child = Process.Start(info))
                {
                    child.WaitForExit();
                    return child.ExitCode;
                }
            }
            finally
            {
                try
                {
                    if (Directory.Exists(dir)) Directory.Delete(dir, true);
                }
                catch
                {
                }
            }
        }
        catch (Exception error)
        {
            if (selfTest) Console.Error.WriteLine(error.Message);
            else MessageBox.Show(error.Message, "D2SteamFix 설치 도우미", MessageBoxButtons.OK, MessageBoxIcon.Error);
            return 1;
        }
    }

    private static Stream Resource(string name)
    {
        return Assembly.GetExecutingAssembly().GetManifestResourceStream(name);
    }
}
