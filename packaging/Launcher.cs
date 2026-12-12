using System;
using System.Diagnostics;
using System.Drawing;
using System.IO;
using System.Reflection;
using System.Text;
using System.Windows.Forms;

internal static class Launcher
{
    private const string HelperFileName = "D2SteamFixHelper.ps1";
    private const string GuideFileName = "사용법 (필독).txt";
    private const string LockFileName = "run.lock";
    private static readonly TimeSpan StaleRuntimeAge = TimeSpan.FromHours(2);

    [STAThread]
    private static int Main(string[] args)
    {
        bool selfTest = args.Length == 1 && String.Equals(args[0], "-SelfTest", StringComparison.OrdinalIgnoreCase);
        try
        {
            if (args.Length == 1 && String.Equals(args[0], "-Guide", StringComparison.OrdinalIgnoreCase))
            {
                return ShowGuide();
            }
            if (args.Length != 0 && !selfTest) return 2;

            string system = Environment.GetFolderPath(Environment.SpecialFolder.System);
            string stateRoot = Path.Combine(
                Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),
                "D2SteamFixHelper");
            string runtimeRoot = Path.Combine(stateRoot, "runtime");
            EnsureSafeDirectory(stateRoot);
            EnsureSafeDirectory(runtimeRoot);

            string dir = Path.Combine(runtimeRoot, "run-" + Guid.NewGuid().ToString("N"));
            Directory.CreateDirectory(dir);
            if (IsReparsePoint(dir))
            {
                throw new InvalidOperationException("재분석 지점(심볼릭 링크/정션) 폴더에서는 실행할 수 없습니다: " + dir);
            }

            string script = Path.Combine(dir, HelperFileName);
            string guide = Path.Combine(dir, GuideFileName);
            string lockPath = Path.Combine(dir, LockFileName);
            FileStream lockStream = null;
            try
            {
                lockStream = new FileStream(lockPath, FileMode.CreateNew, FileAccess.ReadWrite, FileShare.None);
                CleanupStaleRuntimeDirs(stateRoot, runtimeRoot, dir);
                ExtractResource("helper", script);
                ExtractResource("guide", guide);

                var info = new ProcessStartInfo
                {
                    FileName = Path.Combine(system, @"WindowsPowerShell\v1.0\powershell.exe"),
                    Arguments = "-NoLogo -NoProfile -ExecutionPolicy Bypass -STA -File \"" + script + "\"" +
                        " -HelperVersion " + Assembly.GetExecutingAssembly().GetName().Version +
                        (selfTest ? " -SelfTest" : ""),
                    WorkingDirectory = system,
                    UseShellExecute = false,
                    CreateNoWindow = true
                };
                using (var child = Process.Start(info))
                {
                    if (child == null)
                    {
                        throw new InvalidOperationException("PowerShell 프로세스를 시작하지 못했습니다.");
                    }
                    child.WaitForExit();
                    return child.ExitCode;
                }
            }
            finally
            {
                if (lockStream != null)
                {
                    try
                    {
                        lockStream.Dispose();
                    }
                    catch
                    {
                    }
                    lockStream = null;
                }
                TryDeleteKnownFilesAndEmptyDir(dir);
            }
        }
        catch (Exception error)
        {
            if (selfTest) Console.Error.WriteLine(error.Message);
            else MessageBox.Show(error.Message, "D2SteamFix 설치 도우미", MessageBoxButtons.OK, MessageBoxIcon.Error);
            return 1;
        }
    }

    private static int ShowGuide()
    {
        Application.EnableVisualStyles();
        Application.SetCompatibleTextRenderingDefault(false);
        Color bgColor = Color.FromArgb(0x0D, 0x11, 0x18);
        Color surfaceColor = Color.FromArgb(0x13, 0x1A, 0x25);
        Color textColor = Color.FromArgb(0xE6, 0xEC, 0xF5);
        using (var source = Resource("guide"))
        using (var reader = new StreamReader(source, Encoding.UTF8))
        using (var guideFont = CreateGuideFont())
        using (var appIcon = TryLoadAssociatedIcon())
        using (var form = new Form())
        {
            form.SuspendLayout();
            form.AutoScaleDimensions = new SizeF(96f, 96f);
            form.AutoScaleMode = AutoScaleMode.Dpi;
            form.Text = "D2SteamFix 사용법";
            form.Size = new Size(740, 600);
            form.StartPosition = FormStartPosition.CenterScreen;
            form.BackColor = bgColor;
            form.ForeColor = textColor;
            form.Padding = new Padding(12);
            form.Font = guideFont;
            form.KeyPreview = true;
            if (appIcon != null)
            {
                form.Icon = appIcon;
            }

            var box = new TextBox
            {
                Multiline = true,
                ReadOnly = true,
                Dock = DockStyle.Fill,
                BorderStyle = BorderStyle.None,
                ScrollBars = ScrollBars.Vertical,
                BackColor = surfaceColor,
                ForeColor = textColor,
                Font = guideFont,
                Text = reader.ReadToEnd()
            };
            form.Controls.Add(box);
            form.ResumeLayout(false);
            form.PerformLayout();

            form.KeyDown += delegate(object sender, KeyEventArgs e)
            {
                if (e.KeyCode == Keys.Escape)
                {
                    e.Handled = true;
                    e.SuppressKeyPress = true;
                    form.Close();
                }
            };
            form.Shown += delegate
            {
                box.SelectionStart = 0;
                box.SelectionLength = 0;
            };
            Application.Run(form);
        }
        return 0;
    }

    private static Icon TryLoadAssociatedIcon()
    {
        try
        {
            string location = Assembly.GetExecutingAssembly().Location;
            if (!String.IsNullOrEmpty(location) && File.Exists(location))
            {
                return Icon.ExtractAssociatedIcon(location);
            }
        }
        catch
        {
        }
        return null;
    }

    private static Font CreateGuideFont()
    {
        try
        {
            var font = new Font("Malgun Gothic", 9f, FontStyle.Regular, GraphicsUnit.Point);
            if (String.Equals(font.Name, "Malgun Gothic", StringComparison.OrdinalIgnoreCase) ||
                String.Equals(font.Name, "맑은 고딕", StringComparison.OrdinalIgnoreCase))
            {
                return font;
            }
            font.Dispose();
        }
        catch
        {
        }
        Font fallback = SystemFonts.MessageBoxFont ?? SystemFonts.DefaultFont;
        return (Font)fallback.Clone();
    }

    private static void ExtractResource(string name, string destinationPath)
    {
        using (var source = Resource(name))
        using (var output = new FileStream(destinationPath, FileMode.CreateNew, FileAccess.Write, FileShare.None))
        {
            source.CopyTo(output);
        }
    }

    private static void EnsureSafeDirectory(string path)
    {
        if (Directory.Exists(path))
        {
            if (IsReparsePoint(path))
            {
                throw new InvalidOperationException("재분석 지점(심볼릭 링크/정션) 폴더에서는 실행할 수 없습니다: " + path);
            }
            return;
        }
        if (File.Exists(path))
        {
            throw new IOException("폴더 위치에 파일이 존재합니다: " + path);
        }
        Directory.CreateDirectory(path);
        if (IsReparsePoint(path))
        {
            throw new InvalidOperationException("재분석 지점(심볼릭 링크/정션) 폴더에서는 실행할 수 없습니다: " + path);
        }
    }

    private static bool IsReparsePoint(string path)
    {
        return (File.GetAttributes(path) & FileAttributes.ReparsePoint) != 0;
    }

    private static bool IsRunDirName(string name)
    {
        if (String.IsNullOrEmpty(name) || name.Length != 36) return false;
        if (!name.StartsWith("run-", StringComparison.OrdinalIgnoreCase)) return false;
        for (int i = 4; i < 36; i++)
        {
            char c = name[i];
            bool isHex = (c >= '0' && c <= '9') || (c >= 'a' && c <= 'f') || (c >= 'A' && c <= 'F');
            if (!isHex) return false;
        }
        return true;
    }

    private static void TryDeleteKnownFile(string path)
    {
        try
        {
            if (!File.Exists(path)) return;
            FileAttributes attrs = File.GetAttributes(path);
            if ((attrs & FileAttributes.ReparsePoint) != 0 || (attrs & FileAttributes.Directory) != 0) return;
            File.Delete(path);
        }
        catch
        {
        }
    }

    private static void TryDeleteKnownFilesAndEmptyDir(string dir)
    {
        try
        {
            if (!Directory.Exists(dir) || IsReparsePoint(dir)) return;
            TryDeleteKnownFile(Path.Combine(dir, HelperFileName));
            TryDeleteKnownFile(Path.Combine(dir, GuideFileName));
            TryDeleteKnownFile(Path.Combine(dir, LockFileName));
            Directory.Delete(dir, false);
        }
        catch
        {
        }
    }

    private static void CleanupStaleRuntimeDirs(string stateRoot, string runtimeRoot, string currentDir)
    {
        try
        {
            if (!Directory.Exists(stateRoot) || IsReparsePoint(stateRoot)) return;
            if (!Directory.Exists(runtimeRoot) || IsReparsePoint(runtimeRoot)) return;

            string currentFull = Path.GetFullPath(currentDir).TrimEnd(Path.DirectorySeparatorChar, Path.AltDirectorySeparatorChar);
            DateTime cutoffUtc = DateTime.UtcNow - StaleRuntimeAge;

            foreach (string candidate in Directory.GetDirectories(runtimeRoot, "run-*"))
            {
                try
                {
                    if (!IsRunDirName(Path.GetFileName(candidate))) continue;

                    string candidateFull = Path.GetFullPath(candidate).TrimEnd(Path.DirectorySeparatorChar, Path.AltDirectorySeparatorChar);
                    if (String.Equals(candidateFull, currentFull, StringComparison.OrdinalIgnoreCase)) continue;
                    if (IsReparsePoint(candidate)) continue;
                    if (Directory.GetLastWriteTimeUtc(candidate) > cutoffUtc) continue;
                    if (!ContainsOnlyKnownRegularFiles(candidate)) continue;

                    string candidateLock = Path.Combine(candidate, LockFileName);
                    bool lockExisted = File.Exists(candidateLock);
                    if (lockExisted)
                    {
                        FileAttributes lockAttrs = File.GetAttributes(candidateLock);
                        if ((lockAttrs & FileAttributes.ReparsePoint) != 0 || (lockAttrs & FileAttributes.Directory) != 0) continue;
                    }

                    bool safeToDelete = false;
                    using (new FileStream(candidateLock, FileMode.OpenOrCreate, FileAccess.ReadWrite, FileShare.None))
                    {
                        if (ContainsOnlyKnownRegularFiles(candidate))
                        {
                            TryDeleteKnownFile(Path.Combine(candidate, HelperFileName));
                            TryDeleteKnownFile(Path.Combine(candidate, GuideFileName));
                            safeToDelete = true;
                        }
                    }

                    if (safeToDelete)
                    {
                        TryDeleteKnownFile(candidateLock);
                        Directory.Delete(candidate, false);
                    }
                    else if (!lockExisted)
                    {
                        TryDeleteKnownFile(candidateLock);
                    }
                }
                catch
                {
                }
            }
        }
        catch
        {
        }
    }

    private static bool ContainsOnlyKnownRegularFiles(string dir)
    {
        if (Directory.GetDirectories(dir).Length > 0) return false;
        foreach (string file in Directory.GetFiles(dir))
        {
            FileAttributes attrs = File.GetAttributes(file);
            if ((attrs & FileAttributes.ReparsePoint) != 0 || (attrs & FileAttributes.Directory) != 0) return false;
            string name = Path.GetFileName(file);
            if (!String.Equals(name, HelperFileName, StringComparison.OrdinalIgnoreCase) &&
                !String.Equals(name, GuideFileName, StringComparison.OrdinalIgnoreCase) &&
                !String.Equals(name, LockFileName, StringComparison.OrdinalIgnoreCase))
            {
                return false;
            }
        }
        return true;
    }

    private static Stream Resource(string name)
    {
        Stream stream = Assembly.GetExecutingAssembly().GetManifestResourceStream(name);
        if (stream == null)
        {
            throw new InvalidOperationException("내장 리소스를 찾지 못했습니다: " + name);
        }
        return stream;
    }
}
