using System;
using System.Drawing;
using System.IO;
using System.Management.Automation;
using System.Management.Automation.Runspaces;
using System.Reflection;
using System.Runtime.InteropServices;
using System.Text;
using System.Threading;
using System.Windows.Forms;

internal static class Launcher
{
    private const string AppId = "SDS.D2SteamFixHelper";

    [DllImport("shell32.dll", CharSet = CharSet.Unicode, ExactSpelling = true)]
    private static extern int SetCurrentProcessExplicitAppUserModelID(string appId);

    [DllImport("shell32.dll", ExactSpelling = true)]
    private static extern int GetCurrentProcessExplicitAppUserModelID([MarshalAs(UnmanagedType.LPWStr)] out string appId);

    [STAThread]
    private static int Main(string[] args)
    {
        bool selfTest = args.Length == 1 && String.Equals(args[0], "-SelfTest", StringComparison.OrdinalIgnoreCase);
        bool guide = args.Length == 1 && String.Equals(args[0], "-Guide", StringComparison.OrdinalIgnoreCase);
        if (args.Length != 0 && !selfTest && !guide) return 2;

        try
        {
            // 모든 창이 같은 작업 표시줄 그룹에 속하도록 첫 창을 만들기 전에 설정한다.
            int result = SetCurrentProcessExplicitAppUserModelID(AppId);
            if (selfTest)
            {
                string actual;
                Marshal.ThrowExceptionForHR(result);
                Marshal.ThrowExceptionForHR(GetCurrentProcessExplicitAppUserModelID(out actual));
                if (actual != AppId) throw new InvalidOperationException("작업 표시줄 앱 ID가 일치하지 않습니다.");
            }
            if (guide) return ShowGuide();

            string system = Environment.GetFolderPath(Environment.SpecialFolder.System);
            Directory.SetCurrentDirectory(system);
            // PowerShell 7에서 실행해도 .NET Framework 호스트는 Windows PowerShell 모듈을 먼저 찾는다.
            string modules = Path.Combine(system, @"WindowsPowerShell\v1.0\Modules");
            string inherited = Environment.GetEnvironmentVariable("PSModulePath");
            if (!String.IsNullOrEmpty(inherited))
                Environment.SetEnvironmentVariable("PSModulePath", modules + Path.PathSeparator + inherited);
            if (!selfTest)
            {
                EnsureSafeDirectory(Path.Combine(
                    Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),
                    "D2SteamFixHelper"));
            }
            return RunHelper(selfTest);
        }
        catch (Exception error)
        {
            if (selfTest)
            {
                // 콘솔이 없는 WinExe에서도 Verify.ps1이 실패 항목을 UTF-8로 읽을 수 있게 한다.
                using (var writer = new StreamWriter(Console.OpenStandardError(), new UTF8Encoding(false)))
                    writer.WriteLine(error.ToString());
            }
            else MessageBox.Show(error.Message, "D2SteamFix 설치 도우미", MessageBoxButtons.OK, MessageBoxIcon.Error);
            return 1;
        }
    }

    private static int RunHelper(bool selfTest)
    {
        // WPF 창과 이벤트 처리기가 도우미 EXE의 STA 스레드에서 계속 동작한다.
        using (var runspace = RunspaceFactory.CreateRunspace())
        {
            runspace.ApartmentState = ApartmentState.STA;
            runspace.ThreadOptions = PSThreadOptions.UseCurrentThread;
            runspace.Open();
            var previous = Runspace.DefaultRunspace;
            try
            {
                Runspace.DefaultRunspace = runspace;
                using (var engine = PowerShell.Create())
                {
                    engine.Runspace = runspace;
                    if (selfTest) engine.AddScript(ReadText("selfTest")).AddStatement();
                    engine.AddScript(ReadText("helper"))
                          .AddParameter("HelperVersion", Assembly.GetExecutingAssembly().GetName().Version)
                          .AddParameter("EmbeddedGuide", ReadText("guide"));
                    if (selfTest) engine.AddParameter("SelfTest");
                    engine.Invoke();
                    if (selfTest && engine.Streams.Error.Count != 0)
                        throw new InvalidOperationException(engine.Streams.Error[0].ToString());

                    // 기본 런스페이스 호스트는 스크립트의 exit 값을 프로세스로 전달하지 않는다.
                    object exitCode = runspace.SessionStateProxy.GetVariable("HelperExitCode");
                    if (exitCode == null) throw new InvalidOperationException("도우미 종료 코드가 없습니다.");
                    return Convert.ToInt32(exitCode);
                }
            }
            finally { Runspace.DefaultRunspace = previous; }
        }
    }

    private static string ReadText(string name)
    {
        using (var source = Resource(name))
        using (var reader = new StreamReader(source, Encoding.UTF8))
            return reader.ReadToEnd();
    }

    private static int ShowGuide()
    {
        Application.EnableVisualStyles();
        Application.SetCompatibleTextRenderingDefault(false);
        Color bgColor = Color.FromArgb(0x0D, 0x11, 0x18);
        Color surfaceColor = Color.FromArgb(0x13, 0x1A, 0x25);
        Color textColor = Color.FromArgb(0xE6, 0xEC, 0xF5);
        using (var guideFont = CreateGuideFont())
        using (var iconSource = Resource("appIcon"))
        using (var appIcon = new Icon(iconSource, SystemInformation.IconSize))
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
            form.Icon = appIcon;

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
                Text = ReadText("guide")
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
