using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.IO;
using System.IO.Compression;
using System.Reflection;
using System.Runtime.InteropServices;
using System.Text;
using System.Text.RegularExpressions;
using System.Threading;
using System.Windows.Automation;
using System.Windows.Forms;
using Microsoft.Win32;

namespace ResolveSubHotkeysApp
{
    internal static class NativeMethods
    {
        public const int WH_KEYBOARD_LL = 13;
        public const int WM_KEYDOWN = 0x0100;
        public const int WM_KEYUP = 0x0101;
        public const int WM_SYSKEYDOWN = 0x0104;
        public const int WM_SYSKEYUP = 0x0105;
        public const uint LLKHF_INJECTED = 0x00000010;

        public const int VK_RETURN = 0x0D;
        public const int VK_ESCAPE = 0x1B;
        public const int VK_F8 = 0x77;
        public const int VK_SHIFT = 0x10;
        public const int VK_LSHIFT = 0xA0;
        public const int VK_RSHIFT = 0xA1;
        public const int VK_CONTROL = 0x11;
        public const int VK_LCONTROL = 0xA2;
        public const int VK_RCONTROL = 0xA3;
        public const int VK_MENU = 0x12;
        public const int VK_LMENU = 0xA4;
        public const int VK_RMENU = 0xA5;
        public const int VK_LWIN = 0x5B;
        public const int VK_RWIN = 0x5C;
        public const int VK_A = 0x41;

        public const uint INPUT_MOUSE = 0;
        public const uint INPUT_KEYBOARD = 1;
        public const uint KEYEVENTF_KEYUP = 0x0002;
        public const uint MOUSEEVENTF_LEFTDOWN = 0x0002;
        public const uint MOUSEEVENTF_LEFTUP = 0x0004;

        public delegate IntPtr LowLevelKeyboardProc(int nCode, IntPtr wParam, IntPtr lParam);

        [StructLayout(LayoutKind.Sequential)]
        public struct KBDLLHOOKSTRUCT
        {
            public uint vkCode;
            public uint scanCode;
            public uint flags;
            public uint time;
            public IntPtr dwExtraInfo;
        }

        [StructLayout(LayoutKind.Sequential)]
        public struct POINT
        {
            public int X;
            public int Y;
        }

        [StructLayout(LayoutKind.Sequential)]
        public struct RECT
        {
            public int Left;
            public int Top;
            public int Right;
            public int Bottom;
        }

        [StructLayout(LayoutKind.Sequential)]
        public struct MOUSEINPUT
        {
            public int dx;
            public int dy;
            public uint mouseData;
            public uint dwFlags;
            public uint time;
            public IntPtr dwExtraInfo;
        }

        [StructLayout(LayoutKind.Sequential)]
        public struct KEYBDINPUT
        {
            public ushort wVk;
            public ushort wScan;
            public uint dwFlags;
            public uint time;
            public IntPtr dwExtraInfo;
        }

        [StructLayout(LayoutKind.Explicit)]
        public struct INPUTUNION
        {
            [FieldOffset(0)]
            public MOUSEINPUT mi;
            [FieldOffset(0)]
            public KEYBDINPUT ki;
        }

        [StructLayout(LayoutKind.Sequential)]
        public struct INPUT
        {
            public uint type;
            public INPUTUNION u;
        }

        [DllImport("user32.dll")]
        public static extern bool SetProcessDPIAware();

        [DllImport("user32.dll", SetLastError = true)]
        public static extern IntPtr SetWindowsHookEx(int idHook, LowLevelKeyboardProc lpfn, IntPtr hMod, uint dwThreadId);

        [DllImport("user32.dll", SetLastError = true)]
        public static extern bool UnhookWindowsHookEx(IntPtr hhk);

        [DllImport("user32.dll")]
        public static extern IntPtr CallNextHookEx(IntPtr hhk, int nCode, IntPtr wParam, IntPtr lParam);

        [DllImport("kernel32.dll", CharSet = CharSet.Auto)]
        public static extern IntPtr GetModuleHandle(string lpModuleName);

        [DllImport("user32.dll")]
        public static extern short GetAsyncKeyState(int vKey);

        [DllImport("user32.dll")]
        public static extern IntPtr GetForegroundWindow();

        [DllImport("user32.dll", CharSet = CharSet.Unicode)]
        public static extern int GetWindowText(IntPtr hWnd, StringBuilder lpString, int nMaxCount);

        [DllImport("user32.dll")]
        public static extern uint GetWindowThreadProcessId(IntPtr hWnd, out uint lpdwProcessId);

        [DllImport("user32.dll")]
        public static extern bool GetWindowRect(IntPtr hWnd, out RECT lpRect);

        [DllImport("user32.dll")]
        public static extern bool GetCursorPos(out POINT lpPoint);

        [DllImport("user32.dll")]
        public static extern bool SetCursorPos(int X, int Y);

        [DllImport("user32.dll", SetLastError = true)]
        public static extern uint SendInput(uint nInputs, INPUT[] pInputs, int cbSize);

        [DllImport("kernel32.dll", CharSet = CharSet.Unicode)]
        public static extern uint GetPrivateProfileString(string lpAppName, string lpKeyName, string lpDefault, StringBuilder lpReturnedString, uint nSize, string lpFileName);

        [DllImport("kernel32.dll", CharSet = CharSet.Unicode)]
        public static extern bool WritePrivateProfileString(string lpAppName, string lpKeyName, string lpString, string lpFileName);
    }

    // ─────────────── 零 Python 依赖的 DRT 字幕补齐空隙引擎 ───────────────

    internal static class DrtGapFiller
    {
        private static readonly Regex SubGenRe = new Regex(@"(<Sm2TiGenerator\b.*?</Sm2TiGenerator>)", RegexOptions.Singleline | RegexOptions.Compiled);
        private static readonly Regex DbIdRe = new Regex(@"<Sm2TiGenerator\b[^>]*\bDbId=""([^""]+)""", RegexOptions.Compiled);
        private static readonly Regex StartRe = new Regex(@"<Start>(\d+)</Start>", RegexOptions.Compiled);
        private static readonly Regex DurRe = new Regex(@"<Duration>(\d+)</Duration>", RegexOptions.Compiled);

        private sealed class AnchorSpec
        {
            public string Uid;
            public int Sf;
        }

        private sealed class PatchSpec
        {
            public int SubNum;
            public string Uid;
            public int Sf;
            public int OldDur;
            public int NewDur;
        }

        private sealed class SubBlock
        {
            public int MatchStart;
            public int MatchEnd;
            public string Raw;
            public string Uid;
            public int Start;
            public int Dur;
            public bool Used;
        }

        private static string NormUid(string s)
        {
            if (string.IsNullOrEmpty(s)) return "";
            return s.Trim().ToLowerInvariant();
        }

        public static int Run(string drtIn, string drtOut, string specPath, string statusPath)
        {
            try
            {
                List<AnchorSpec> anchors = new List<AnchorSpec>();
                List<PatchSpec> patches = new List<PatchSpec>();

                string[] lines = File.ReadAllLines(specPath, Encoding.UTF8);
                foreach (string rawLine in lines)
                {
                    if (string.IsNullOrEmpty(rawLine)) continue;
                    string[] cols = rawLine.Split('\t');
                    if (cols[0] == "ANCHOR" && cols.Length >= 3)
                    {
                        AnchorSpec a = new AnchorSpec();
                        a.Uid = NormUid(cols[1]);
                        int sf;
                        if (int.TryParse(cols[2], out sf))
                        {
                            a.Sf = sf;
                            anchors.Add(a);
                        }
                    }
                    else if (cols[0] == "PATCH" && cols.Length >= 6)
                    {
                        PatchSpec p = new PatchSpec();
                        int num, sf, od, nd;
                        int.TryParse(cols[1], out num);
                        p.SubNum = num;
                        p.Uid = NormUid(cols[2]);
                        if (int.TryParse(cols[3], out sf) && int.TryParse(cols[4], out od) && int.TryParse(cols[5], out nd))
                        {
                            p.Sf = sf;
                            p.OldDur = od;
                            p.NewDur = nd;
                            patches.Add(p);
                        }
                    }
                }

                if (patches.Count == 0)
                {
                    File.WriteAllText(statusPath, "OK|0", new UTF8Encoding(false));
                    return 0;
                }

                string chosenEntryName = null;
                string chosenXml = null;
                int bestScore = int.MinValue;
                int bestMatched = 0;

                using (ZipArchive zin = ZipFile.OpenRead(drtIn))
                {
                    foreach (ZipArchiveEntry entry in zin.Entries)
                    {
                        if (!entry.FullName.StartsWith("SeqContainer/", StringComparison.OrdinalIgnoreCase)
                            || !entry.FullName.EndsWith(".xml", StringComparison.OrdinalIgnoreCase))
                            continue;

                        string xml;
                        using (StreamReader sr = new StreamReader(entry.Open(), Encoding.UTF8))
                        {
                            xml = sr.ReadToEnd();
                        }

                        int matched;
                        int score = ScoreSeqXml(xml, anchors, out matched);
                        if (score > bestScore)
                        {
                            bestScore = score;
                            bestMatched = matched;
                            chosenEntryName = entry.FullName;
                            chosenXml = xml;
                        }
                    }

                    if (chosenEntryName == null || bestMatched <= 0)
                        throw new InvalidOperationException("无法在 DRT 中定位当前时间线的 SeqContainer XML");

                    int vecStart = chosenXml.IndexOf("<SubtitleTrackVec>", StringComparison.Ordinal);
                    int vecEnd = chosenXml.IndexOf("</SubtitleTrackVec>", StringComparison.Ordinal);
                    if (vecStart < 0 || vecEnd < 0 || vecEnd <= vecStart)
                        throw new InvalidOperationException("选中的 SeqContainer 中找不到 SubtitleTrackVec");

                    string head = chosenXml.Substring(0, vecStart);
                    string body = chosenXml.Substring(vecStart, vecEnd - vecStart);
                    string tail = chosenXml.Substring(vecEnd);

                    List<SubBlock> blocks = ParseSubBlocks(body);
                    if (blocks.Count == 0)
                        throw new InvalidOperationException("SubtitleTrackVec 中没有有效字幕块");

                    List<KeyValuePair<SubBlock, string>> replacements = new List<KeyValuePair<SubBlock, string>>();
                    List<PatchSpec> appliedPatches = new List<PatchSpec>();

                    foreach (PatchSpec p in patches)
                    {
                        SubBlock target = null;
                        if (!string.IsNullOrEmpty(p.Uid))
                        {
                            foreach (SubBlock b in blocks)
                            {
                                if (!b.Used && b.Uid == p.Uid)
                                {
                                    target = b;
                                    break;
                                }
                            }
                        }
                        if (target == null)
                        {
                            int bestDiff = int.MaxValue;
                            foreach (SubBlock b in blocks)
                            {
                                if (!b.Used && b.Start == p.Sf)
                                {
                                    int diff = Math.Abs(b.Dur - p.OldDur);
                                    if (diff < bestDiff)
                                    {
                                        bestDiff = diff;
                                        target = b;
                                    }
                                }
                            }
                        }

                        if (target == null) continue;
                        target.Used = true;

                        bool replaced = false;
                        string newBlock = DurRe.Replace(target.Raw, delegate(Match m)
                        {
                            if (!replaced)
                            {
                                replaced = true;
                                return "<Duration>" + p.NewDur.ToString() + "</Duration>";
                            }
                            return m.Value;
                        });

                        if (replaced)
                        {
                            replacements.Add(new KeyValuePair<SubBlock, string>(target, newBlock));
                            PatchSpec exp = new PatchSpec();
                            exp.Uid = target.Uid;
                            exp.Sf = target.Start;
                            exp.NewDur = p.NewDur;
                            appliedPatches.Add(exp);
                        }
                    }

                    if (replacements.Count == 0)
                        throw new InvalidOperationException("没有任何空隙字幕成功改写");

                    replacements.Sort((a, b) => b.Key.MatchStart.CompareTo(a.Key.MatchStart));
                    StringBuilder sbBody = new StringBuilder(body);
                    foreach (KeyValuePair<SubBlock, string> rep in replacements)
                    {
                        sbBody.Remove(rep.Key.MatchStart, rep.Key.MatchEnd - rep.Key.MatchStart);
                        sbBody.Insert(rep.Key.MatchStart, rep.Value);
                    }

                    string updatedXml = head + sbBody.ToString() + tail;

                    if (File.Exists(drtOut)) File.Delete(drtOut);
                    using (ZipArchive zout = ZipFile.Open(drtOut, ZipArchiveMode.Create))
                    {
                        foreach (ZipArchiveEntry entry in zin.Entries)
                        {
                            ZipArchiveEntry dstEntry = zout.CreateEntry(entry.FullName, CompressionLevel.Optimal);
                            using (Stream outStream = dstEntry.Open())
                            {
                                if (entry.FullName == chosenEntryName)
                                {
                                    byte[] utf8Bytes = new UTF8Encoding(false).GetBytes(updatedXml);
                                    outStream.Write(utf8Bytes, 0, utf8Bytes.Length);
                                }
                                else
                                {
                                    using (Stream inStream = entry.Open())
                                    {
                                        inStream.CopyTo(outStream);
                                    }
                                }
                            }
                        }
                    }

                    using (ZipArchive zchk = ZipFile.OpenRead(drtOut))
                    {
                        ZipArchiveEntry chkEntry = zchk.GetEntry(chosenEntryName);
                        string chkXml;
                        using (StreamReader sr = new StreamReader(chkEntry.Open(), Encoding.UTF8))
                        {
                            chkXml = sr.ReadToEnd();
                        }
                        int vs2 = chkXml.IndexOf("<SubtitleTrackVec>", StringComparison.Ordinal);
                        int ve2 = chkXml.IndexOf("</SubtitleTrackVec>", StringComparison.Ordinal);
                        List<SubBlock> chkBlocks = ParseSubBlocks(chkXml.Substring(vs2, ve2 - vs2));
                        foreach (PatchSpec exp in appliedPatches)
                        {
                            bool ok = false;
                            foreach (SubBlock cb in chkBlocks)
                            {
                                if (cb.Used) continue;
                                bool idMatch = (!string.IsNullOrEmpty(exp.Uid) && cb.Uid == exp.Uid)
                                    || (string.IsNullOrEmpty(exp.Uid) && cb.Start == exp.Sf && cb.Dur == exp.NewDur);
                                if (idMatch && cb.Dur == exp.NewDur)
                                {
                                    cb.Used = true;
                                    ok = true;
                                    break;
                                }
                            }
                            if (!ok)
                                throw new InvalidOperationException("DRT 二次校验未通过，已中止导入");
                        }
                    }

                    File.WriteAllText(statusPath, "OK|" + replacements.Count.ToString(), new UTF8Encoding(false));
                    return 0;
                }
            }
            catch (Exception ex)
            {
                try { File.WriteAllText(statusPath, "ERR|" + ex.Message, new UTF8Encoding(false)); } catch { }
                return 2;
            }
        }

        private static List<SubBlock> ParseSubBlocks(string body)
        {
            List<SubBlock> list = new List<SubBlock>();
            MatchCollection mc = SubGenRe.Matches(body);
            foreach (Match m in mc)
            {
                string raw = m.Groups[1].Value;
                Match ms = StartRe.Match(raw);
                Match md = DurRe.Match(raw);
                if (!ms.Success || !md.Success) continue;
                int st, du;
                if (!int.TryParse(ms.Groups[1].Value, out st) || !int.TryParse(md.Groups[1].Value, out du))
                    continue;
                Match mu = DbIdRe.Match(raw);
                SubBlock sb = new SubBlock();
                sb.MatchStart = m.Groups[1].Index;
                sb.MatchEnd = m.Groups[1].Index + m.Groups[1].Length;
                sb.Raw = raw;
                sb.Uid = mu.Success ? NormUid(mu.Groups[1].Value) : "";
                sb.Start = st;
                sb.Dur = du;
                list.Add(sb);
            }
            return list;
        }

        private static int ScoreSeqXml(string xml, List<AnchorSpec> anchors, out int matched)
        {
            matched = 0;
            int vs = xml.IndexOf("<SubtitleTrackVec>", StringComparison.Ordinal);
            int ve = xml.IndexOf("</SubtitleTrackVec>", StringComparison.Ordinal);
            if (vs < 0 || ve < 0 || ve <= vs) return -999999;

            List<SubBlock> blocks = ParseSubBlocks(xml.Substring(vs, ve - vs));
            if (anchors.Count == 0) return blocks.Count;

            Dictionary<string, int> uidPool = new Dictionary<string, int>();
            Dictionary<int, int> stPool = new Dictionary<int, int>();
            foreach (SubBlock b in blocks)
            {
                if (!string.IsNullOrEmpty(b.Uid))
                    uidPool[b.Uid] = (uidPool.ContainsKey(b.Uid) ? uidPool[b.Uid] : 0) + 1;
                stPool[b.Start] = (stPool.ContainsKey(b.Start) ? stPool[b.Start] : 0) + 1;
            }

            int uidMatched = 0;
            int stMatched = 0;
            foreach (AnchorSpec a in anchors)
            {
                if (!string.IsNullOrEmpty(a.Uid) && uidPool.ContainsKey(a.Uid) && uidPool[a.Uid] > 0)
                {
                    uidMatched++;
                    uidPool[a.Uid]--;
                }
                if (stPool.ContainsKey(a.Sf) && stPool[a.Sf] > 0)
                {
                    stMatched++;
                    stPool[a.Sf]--;
                }
            }

            matched = Math.Max(uidMatched, stMatched);
            int penalty = Math.Abs(blocks.Count - anchors.Count);
            return uidMatched * 5000 + stMatched * 1000 - penalty * 10;
        }
    }

    // ─────────────── 抗锯齿圆角自绘 UI 控件库 ───────────────

    internal static class UiDraw
    {
        public static GraphicsPath RoundRect(RectangleF r, float radius)
        {
            GraphicsPath path = new GraphicsPath();
            float d = radius * 2.0f;
            if (d <= 0.5f || r.Width <= 1f || r.Height <= 1f)
            {
                path.AddRectangle(r);
                return path;
            }
            if (d > r.Width) d = r.Width;
            if (d > r.Height) d = r.Height;

            path.AddArc(r.X, r.Y, d, d, 180f, 90f);
            path.AddArc(r.Right - d, r.Y, d, d, 270f, 90f);
            path.AddArc(r.Right - d, r.Bottom - d, d, d, 0f, 90f);
            path.AddArc(r.X, r.Bottom - d, d, d, 90f, 90f);
            path.CloseFigure();
            return path;
        }
    }

    internal sealed class RoundedCard : Panel
    {
        public string HeaderTitle = "";
        public float CornerRadius = 10f;
        public int HeaderHeight = 36;
        public Font HeaderFont;

        public RoundedCard()
        {
            SetStyle(ControlStyles.AllPaintingInWmPaint | ControlStyles.OptimizedDoubleBuffer | ControlStyles.UserPaint | ControlStyles.ResizeRedraw, true);
            BackColor = Color.FromArgb(36, 36, 43);
            ForeColor = Color.FromArgb(228, 228, 234);
        }

        protected override void OnPaint(PaintEventArgs e)
        {
            Graphics g = e.Graphics;
            g.Clear(Parent != null ? Parent.BackColor : Color.FromArgb(27, 27, 32));
            g.SmoothingMode = SmoothingMode.AntiAlias;
            g.PixelOffsetMode = PixelOffsetMode.HighQuality;

            RectangleF rect = new RectangleF(0.5f, 0.5f, Width - 2f, Height - 2f);
            using (GraphicsPath path = UiDraw.RoundRect(rect, CornerRadius))
            using (SolidBrush fill = new SolidBrush(BackColor))
            using (Pen border = new Pen(Color.FromArgb(68, 68, 80), 1.1f))
            {
                g.FillPath(fill, path);
                g.DrawPath(border, path);
            }

            if (!string.IsNullOrEmpty(HeaderTitle))
            {
                Rectangle titleRect = new Rectangle((int)(CornerRadius + 6), 0, Width - (int)(CornerRadius * 2 + 12), HeaderHeight);
                TextRenderer.DrawText(
                    g, HeaderTitle, HeaderFont ?? Font, titleRect,
                    Color.FromArgb(215, 218, 226),
                    TextFormatFlags.Left | TextFormatFlags.VerticalCenter | TextFormatFlags.NoPrefix | TextFormatFlags.EndEllipsis
                );
                using (Pen linePen = new Pen(Color.FromArgb(52, 52, 62), 1f))
                {
                    g.DrawLine(linePen, 12, HeaderHeight, Width - 13, HeaderHeight);
                }
            }
        }
    }

    internal sealed class RoundedKeyBadge : Control
    {
        public float CornerRadius = 6f;
        public bool IsRecording = false;
        private bool _hover = false;

        public RoundedKeyBadge()
        {
            SetStyle(ControlStyles.AllPaintingInWmPaint | ControlStyles.OptimizedDoubleBuffer | ControlStyles.UserPaint | ControlStyles.ResizeRedraw, true);
            Cursor = Cursors.Hand;
            ForeColor = Color.FromArgb(127, 217, 98);
        }

        protected override void OnMouseEnter(EventArgs e) { _hover = true; Invalidate(); base.OnMouseEnter(e); }
        protected override void OnMouseLeave(EventArgs e) { _hover = false; Invalidate(); base.OnMouseLeave(e); }

        protected override void OnPaint(PaintEventArgs e)
        {
            Graphics g = e.Graphics;
            g.Clear(Parent != null ? Parent.BackColor : Color.FromArgb(36, 36, 43));
            g.SmoothingMode = SmoothingMode.AntiAlias;
            g.PixelOffsetMode = PixelOffsetMode.HighQuality;

            Color bg = IsRecording ? Color.FromArgb(46, 38, 22) : (_hover ? Color.FromArgb(31, 32, 39) : Color.FromArgb(24, 24, 30));
            Color bd = IsRecording ? Color.FromArgb(255, 190, 76) : (_hover ? Color.FromArgb(126, 168, 235) : Color.FromArgb(76, 76, 90));
            Color fg = IsRecording ? Color.FromArgb(255, 216, 130) : ForeColor;

            RectangleF rect = new RectangleF(0.5f, 0.5f, Width - 2f, Height - 2f);
            using (GraphicsPath path = UiDraw.RoundRect(rect, CornerRadius))
            using (SolidBrush fill = new SolidBrush(bg))
            using (Pen pen = new Pen(bd, 1.1f))
            {
                g.FillPath(fill, path);
                g.DrawPath(pen, path);
            }

            TextRenderer.DrawText(
                g, Text ?? "", Font, new Rectangle(2, 0, Width - 4, Height),
                fg, TextFormatFlags.HorizontalCenter | TextFormatFlags.VerticalCenter | TextFormatFlags.NoPrefix | TextFormatFlags.SingleLine
            );
        }
    }

    internal sealed class RoundedButton : Control
    {
        public float CornerRadius = 6f;
        public Color NormalBack = Color.FromArgb(44, 45, 52);
        public Color HoverBack = Color.FromArgb(58, 60, 70);
        public Color PressBack = Color.FromArgb(32, 33, 38);
        public Color NormalBorder = Color.FromArgb(85, 86, 98);
        public Color HoverBorder = Color.FromArgb(138, 180, 248);
        public Color NormalFore = Color.FromArgb(228, 228, 234);
        public Color HoverFore = Color.White;

        private bool _hover = false;
        private bool _pressed = false;

        public RoundedButton()
        {
            SetStyle(ControlStyles.AllPaintingInWmPaint | ControlStyles.OptimizedDoubleBuffer | ControlStyles.UserPaint | ControlStyles.ResizeRedraw | ControlStyles.StandardClick, true);
            Cursor = Cursors.Hand;
        }

        protected override void OnMouseEnter(EventArgs e) { _hover = true; Invalidate(); base.OnMouseEnter(e); }
        protected override void OnMouseLeave(EventArgs e) { _hover = false; _pressed = false; Invalidate(); base.OnMouseLeave(e); }
        protected override void OnMouseDown(MouseEventArgs e) { if (e.Button == MouseButtons.Left) { _pressed = true; Invalidate(); } base.OnMouseDown(e); }
        protected override void OnMouseUp(MouseEventArgs e) { _pressed = false; Invalidate(); base.OnMouseUp(e); }

        protected override void OnPaint(PaintEventArgs e)
        {
            Graphics g = e.Graphics;
            g.Clear(Parent != null ? Parent.BackColor : Color.FromArgb(27, 27, 32));
            g.SmoothingMode = SmoothingMode.AntiAlias;
            g.PixelOffsetMode = PixelOffsetMode.HighQuality;

            Color bg = _pressed ? PressBack : (_hover ? HoverBack : NormalBack);
            Color bd = _hover ? HoverBorder : NormalBorder;
            Color fg = _hover ? HoverFore : NormalFore;

            RectangleF rect = new RectangleF(0.5f, 0.5f, Width - 2f, Height - 2f);
            using (GraphicsPath path = UiDraw.RoundRect(rect, CornerRadius))
            using (SolidBrush fill = new SolidBrush(bg))
            using (Pen pen = new Pen(bd, 1.15f))
            {
                g.FillPath(fill, path);
                g.DrawPath(pen, path);
            }

            TextRenderer.DrawText(
                g, Text ?? "", Font, new Rectangle(2, 0, Width - 4, Height),
                fg, TextFormatFlags.HorizontalCenter | TextFormatFlags.VerticalCenter | TextFormatFlags.NoPrefix | TextFormatFlags.SingleLine
            );
        }
    }

    internal sealed class RoundedCheckBox : Control
    {
        private bool _checked = false;
        private bool _hover = false;
        public float BoxSize = 18f;
        public float BoxRadius = 5f;
        public event EventHandler CheckedChanged;

        public bool Checked
        {
            get { return _checked; }
            set
            {
                if (_checked != value)
                {
                    _checked = value;
                    Invalidate();
                    if (CheckedChanged != null) CheckedChanged(this, EventArgs.Empty);
                }
            }
        }

        public RoundedCheckBox()
        {
            SetStyle(ControlStyles.AllPaintingInWmPaint | ControlStyles.OptimizedDoubleBuffer | ControlStyles.UserPaint | ControlStyles.ResizeRedraw, true);
            Cursor = Cursors.Hand;
            ForeColor = Color.FromArgb(224, 224, 230);
        }

        protected override void OnMouseEnter(EventArgs e) { _hover = true; Invalidate(); base.OnMouseEnter(e); }
        protected override void OnMouseLeave(EventArgs e) { _hover = false; Invalidate(); base.OnMouseLeave(e); }
        protected override void OnClick(EventArgs e)
        {
            Checked = !Checked;
            base.OnClick(e);
        }

        protected override void OnPaint(PaintEventArgs e)
        {
            Graphics g = e.Graphics;
            g.Clear(Parent != null ? Parent.BackColor : Color.FromArgb(36, 36, 43));
            g.SmoothingMode = SmoothingMode.AntiAlias;
            g.PixelOffsetMode = PixelOffsetMode.HighQuality;

            float by = (Height - BoxSize) / 2.0f;
            RectangleF boxRect = new RectangleF(1f, by, BoxSize, BoxSize);

            Color boxBg = _checked ? Color.FromArgb(37, 99, 235) : (_hover ? Color.FromArgb(44, 46, 54) : Color.FromArgb(25, 25, 31));
            Color boxBd = _checked ? Color.FromArgb(96, 165, 250) : (_hover ? Color.FromArgb(138, 180, 248) : Color.FromArgb(92, 94, 108));

            using (GraphicsPath path = UiDraw.RoundRect(boxRect, BoxRadius))
            using (SolidBrush fill = new SolidBrush(boxBg))
            using (Pen pen = new Pen(boxBd, 1.2f))
            {
                g.FillPath(fill, path);
                g.DrawPath(pen, path);
            }

            if (_checked)
            {
                float penW = Math.Max(1.8f, BoxSize * 0.12f);
                using (Pen chkPen = new Pen(Color.White, penW))
                {
                    chkPen.StartCap = LineCap.Round;
                    chkPen.EndCap = LineCap.Round;
                    chkPen.LineJoin = LineJoin.Round;
                    PointF p1 = new PointF(boxRect.X + BoxSize * 0.24f, boxRect.Y + BoxSize * 0.52f);
                    PointF p2 = new PointF(boxRect.X + BoxSize * 0.44f, boxRect.Y + BoxSize * 0.72f);
                    PointF p3 = new PointF(boxRect.X + BoxSize * 0.78f, boxRect.Y + BoxSize * 0.30f);
                    g.DrawLines(chkPen, new PointF[] { p1, p2, p3 });
                }
            }

            int textLeft = (int)(BoxSize + 9f);
            Rectangle textRect = new Rectangle(textLeft, 0, Math.Max(10, Width - textLeft), Height);
            Color fg = _hover ? Color.White : ForeColor;
            TextRenderer.DrawText(
                g, Text ?? "", Font, textRect, fg,
                TextFormatFlags.Left | TextFormatFlags.VerticalCenter | TextFormatFlags.NoPrefix | TextFormatFlags.SingleLine
            );
        }
    }

    internal sealed class RoundedStepper : Control
    {
        public int Minimum = 10;
        public int Maximum = 500;
        public int Step = 5;
        public float CornerRadius = 6f;
        private int _val = 30;
        private int _hoverZone = 0; // 0=none, -1=left, 1=right

        public int Value
        {
            get { return _val; }
            set
            {
                int clamped = Math.Max(Minimum, Math.Min(Maximum, value));
                if (_val != clamped)
                {
                    _val = clamped;
                    Invalidate();
                }
            }
        }

        public RoundedStepper()
        {
            SetStyle(ControlStyles.AllPaintingInWmPaint | ControlStyles.OptimizedDoubleBuffer | ControlStyles.UserPaint | ControlStyles.ResizeRedraw, true);
            Cursor = Cursors.Hand;
            ForeColor = Color.White;
        }

        private int BtnWidth { get { return Math.Max(20, Height); } }

        protected override void OnMouseMove(MouseEventArgs e)
        {
            int bw = BtnWidth;
            int nz = (e.X <= bw) ? -1 : ((e.X >= Width - bw) ? 1 : 0);
            if (nz != _hoverZone) { _hoverZone = nz; Invalidate(); }
            base.OnMouseMove(e);
        }

        protected override void OnMouseLeave(EventArgs e)
        {
            _hoverZone = 0;
            Invalidate();
            base.OnMouseLeave(e);
        }

        protected override void OnMouseDown(MouseEventArgs e)
        {
            if (e.Button == MouseButtons.Left)
            {
                int bw = BtnWidth;
                if (e.X <= bw) Value -= Step;
                else if (e.X >= Width - bw) Value += Step;
            }
            base.OnMouseDown(e);
        }

        protected override void OnMouseWheel(MouseEventArgs e)
        {
            if (e.Delta > 0) Value += Step;
            else if (e.Delta < 0) Value -= Step;
            base.OnMouseWheel(e);
        }

        protected override void OnPaint(PaintEventArgs e)
        {
            Graphics g = e.Graphics;
            g.Clear(Parent != null ? Parent.BackColor : Color.FromArgb(36, 36, 43));
            g.SmoothingMode = SmoothingMode.AntiAlias;
            g.PixelOffsetMode = PixelOffsetMode.HighQuality;

            RectangleF rect = new RectangleF(0.5f, 0.5f, Width - 2f, Height - 2f);
            Color bd = (_hoverZone != 0) ? Color.FromArgb(126, 168, 235) : Color.FromArgb(76, 76, 90);
            using (GraphicsPath path = UiDraw.RoundRect(rect, CornerRadius))
            using (SolidBrush bg = new SolidBrush(Color.FromArgb(24, 24, 30)))
            using (Pen pen = new Pen(bd, 1.1f))
            {
                g.FillPath(bg, path);

                int bw = BtnWidth;
                Region oldClip = g.Clip;
                g.SetClip(path);
                if (_hoverZone == -1)
                {
                    using (SolidBrush hb = new SolidBrush(Color.FromArgb(52, 56, 68)))
                        g.FillRectangle(hb, 0, 0, bw, Height);
                }
                else if (_hoverZone == 1)
                {
                    using (SolidBrush hb = new SolidBrush(Color.FromArgb(52, 56, 68)))
                        g.FillRectangle(hb, Width - bw, 0, bw, Height);
                }
                g.Clip = oldClip;
                oldClip.Dispose();

                using (Pen sep = new Pen(Color.FromArgb(56, 56, 66), 1f))
                {
                    g.DrawLine(sep, bw, 4, bw, Height - 5);
                    g.DrawLine(sep, Width - bw, 4, Width - bw, Height - 5);
                }

                g.DrawPath(pen, path);

                TextRenderer.DrawText(g, "−", Font, new Rectangle(0, 0, bw, Height),
                    _hoverZone == -1 ? Color.White : Color.FromArgb(190, 195, 205),
                    TextFormatFlags.HorizontalCenter | TextFormatFlags.VerticalCenter | TextFormatFlags.SingleLine);
                TextRenderer.DrawText(g, "+", Font, new Rectangle(Width - bw, 0, bw, Height),
                    _hoverZone == 1 ? Color.White : Color.FromArgb(190, 195, 205),
                    TextFormatFlags.HorizontalCenter | TextFormatFlags.VerticalCenter | TextFormatFlags.SingleLine);
                TextRenderer.DrawText(g, _val.ToString() + " ms", Font, new Rectangle(bw, 0, Width - bw * 2, Height),
                    ForeColor,
                    TextFormatFlags.HorizontalCenter | TextFormatFlags.VerticalCenter | TextFormatFlags.SingleLine);
            }
        }
    }

    // ─────────────── 快捷键模型与配置 ───────────────

    internal sealed class KeyBinding
    {
        public bool Ctrl;
        public bool Alt;
        public bool Shift;
        public bool Win;
        public int Vk;

        public bool Matches(bool ctrl, bool alt, bool shift, bool win, int vk)
        {
            if (Vk <= 0) return false;
            return Ctrl == ctrl && Alt == alt && Shift == shift && Win == win && Vk == vk;
        }

        public string Serialize()
        {
            if (Vk <= 0) return "";
            List<string> parts = new List<string>();
            if (Ctrl) parts.Add("Ctrl");
            if (Alt) parts.Add("Alt");
            if (Shift) parts.Add("Shift");
            if (Win) parts.Add("Win");
            parts.Add(VkToName(Vk));
            return string.Join("+", parts.ToArray());
        }

        public string ToDisplayText()
        {
            if (Vk <= 0) return "（未启用）";
            List<string> parts = new List<string>();
            if (Ctrl) parts.Add("Ctrl");
            if (Alt) parts.Add("Alt");
            if (Shift) parts.Add("Shift");
            if (Win) parts.Add("Win");
            parts.Add(VkToName(Vk));
            return string.Join(" + ", parts.ToArray());
        }

        public static KeyBinding Parse(string raw)
        {
            KeyBinding kb = new KeyBinding();
            if (string.IsNullOrEmpty(raw)) return kb;
            string[] tokens = raw.Split(new char[] { '+' }, StringSplitOptions.RemoveEmptyEntries);
            foreach (string t in tokens)
            {
                string s = t.Trim();
                if (string.Equals(s, "Ctrl", StringComparison.OrdinalIgnoreCase) || string.Equals(s, "Control", StringComparison.OrdinalIgnoreCase))
                    kb.Ctrl = true;
                else if (string.Equals(s, "Alt", StringComparison.OrdinalIgnoreCase))
                    kb.Alt = true;
                else if (string.Equals(s, "Shift", StringComparison.OrdinalIgnoreCase))
                    kb.Shift = true;
                else if (string.Equals(s, "Win", StringComparison.OrdinalIgnoreCase))
                    kb.Win = true;
                else
                    kb.Vk = NameToVk(s);
            }
            return kb;
        }

        public static string VkToName(int vk)
        {
            if (vk == 0x0D) return "Enter";
            if (vk == 0x09) return "Tab";
            if (vk == 0x20) return "Space";
            if (vk == 0x08) return "Backspace";
            if (vk == 0x26) return "Up";
            if (vk == 0x28) return "Down";
            if (vk == 0x25) return "Left";
            if (vk == 0x27) return "Right";
            if (vk == 0x21) return "PageUp";
            if (vk == 0x22) return "PageDown";
            if (vk == 0x2E) return "Delete";
            if (vk >= 0x70 && vk <= 0x87) return "F" + (vk - 0x6F).ToString();
            if ((vk >= 0x30 && vk <= 0x39) || (vk >= 0x41 && vk <= 0x5A))
                return ((char)vk).ToString();
            Keys k = (Keys)vk;
            return k.ToString();
        }

        public static int NameToVk(string name)
        {
            if (string.Equals(name, "Enter", StringComparison.OrdinalIgnoreCase) || string.Equals(name, "Return", StringComparison.OrdinalIgnoreCase))
                return 0x0D;
            if (string.Equals(name, "Tab", StringComparison.OrdinalIgnoreCase)) return 0x09;
            if (string.Equals(name, "Space", StringComparison.OrdinalIgnoreCase)) return 0x20;
            if (string.Equals(name, "Backspace", StringComparison.OrdinalIgnoreCase)) return 0x08;
            if (string.Equals(name, "Up", StringComparison.OrdinalIgnoreCase)) return 0x26;
            if (string.Equals(name, "Down", StringComparison.OrdinalIgnoreCase)) return 0x28;
            if (string.Equals(name, "Left", StringComparison.OrdinalIgnoreCase)) return 0x25;
            if (string.Equals(name, "Right", StringComparison.OrdinalIgnoreCase)) return 0x27;
            if (string.Equals(name, "PageUp", StringComparison.OrdinalIgnoreCase)) return 0x21;
            if (string.Equals(name, "PageDown", StringComparison.OrdinalIgnoreCase)) return 0x22;
            if (string.Equals(name, "Delete", StringComparison.OrdinalIgnoreCase)) return 0x2E;
            if (name.Length == 1)
            {
                char c = char.ToUpperInvariant(name[0]);
                if ((c >= '0' && c <= '9') || (c >= 'A' && c <= 'Z'))
                    return (int)c;
            }
            try
            {
                Keys parsed = (Keys)Enum.Parse(typeof(Keys), name, true);
                return (int)parsed;
            }
            catch
            {
                return 0;
            }
        }
    }

    internal sealed class AppConfig
    {
        public string IniPath;
        public KeyBinding HkNext;
        public KeyBinding HkPrev;
        public KeyBinding HkNewline;
        public KeyBinding HkFocus;
        public KeyBinding HkPanel;

        public bool AutoSelectAll;
        public int ClickDelayMs;
        public bool ExitWithResolve;
        public bool AutoRunWatcher;
        public bool ShowTrayIcon;

        public bool Calibrated;
        public int CapFromTopRightX;
        public int CapFromTopRightY;
        public int PrevFromTopRightX;
        public int PrevFromTopRightY;
        public int NextFromTopRightX;
        public int NextFromTopRightY;

        public AppConfig(string iniPath)
        {
            IniPath = iniPath;
            Load();
        }

        private string ReadStr(string sec, string key, string defVal)
        {
            StringBuilder sb = new StringBuilder(256);
            NativeMethods.GetPrivateProfileString(sec, key, defVal, sb, 256, IniPath);
            return sb.ToString();
        }

        private int ReadInt(string sec, string key, int defVal)
        {
            int v;
            if (int.TryParse(ReadStr(sec, key, defVal.ToString()), out v))
                return v;
            return defVal;
        }

        public void Load()
        {
            HkNext = KeyBinding.Parse(ReadStr("Hotkeys", "Next", "Enter"));
            HkPrev = KeyBinding.Parse(ReadStr("Hotkeys", "Prev", "Shift+Enter"));
            HkNewline = KeyBinding.Parse(ReadStr("Hotkeys", "Newline", "Alt+Enter"));
            HkFocus = KeyBinding.Parse(ReadStr("Hotkeys", "FocusBox", "F2"));
            HkPanel = KeyBinding.Parse(ReadStr("Hotkeys", "OpenPanel", "Ctrl+Alt+S"));

            AutoSelectAll = ReadInt("Options", "AutoSelectAll", 1) != 0;
            ClickDelayMs = Math.Max(10, Math.Min(500, ReadInt("Options", "ClickDelayMs", 30)));
            ExitWithResolve = ReadInt("Options", "ExitWithResolve", 1) != 0;
            ShowTrayIcon = ReadInt("Options", "ShowTrayIcon", 0) != 0;
            AutoRunWatcher = IsRegistryWatcherEnabled();

            Calibrated = ReadInt("Calib", "Calibrated", 0) != 0;
            CapFromTopRightX = ReadInt("Calib", "CapFromTopRightX", -180);
            CapFromTopRightY = ReadInt("Calib", "CapFromTopRightY", 185);
            PrevFromTopRightX = ReadInt("Calib", "PrevFromTopRightX", 0);
            PrevFromTopRightY = ReadInt("Calib", "PrevFromTopRightY", 0);
            NextFromTopRightX = ReadInt("Calib", "NextFromTopRightX", 0);
            NextFromTopRightY = ReadInt("Calib", "NextFromTopRightY", 0);
        }

        public void Save()
        {
            NativeMethods.WritePrivateProfileString("Hotkeys", "Next", HkNext.Serialize(), IniPath);
            NativeMethods.WritePrivateProfileString("Hotkeys", "Prev", HkPrev.Serialize(), IniPath);
            NativeMethods.WritePrivateProfileString("Hotkeys", "Newline", HkNewline.Serialize(), IniPath);
            NativeMethods.WritePrivateProfileString("Hotkeys", "FocusBox", HkFocus.Serialize(), IniPath);
            NativeMethods.WritePrivateProfileString("Hotkeys", "OpenPanel", HkPanel.Serialize(), IniPath);

            NativeMethods.WritePrivateProfileString("Options", "AutoSelectAll", AutoSelectAll ? "1" : "0", IniPath);
            NativeMethods.WritePrivateProfileString("Options", "ClickDelayMs", ClickDelayMs.ToString(), IniPath);
            NativeMethods.WritePrivateProfileString("Options", "ExitWithResolve", ExitWithResolve ? "1" : "0", IniPath);
            NativeMethods.WritePrivateProfileString("Options", "ShowTrayIcon", ShowTrayIcon ? "1" : "0", IniPath);

            NativeMethods.WritePrivateProfileString("Calib", "Calibrated", Calibrated ? "1" : "0", IniPath);
            NativeMethods.WritePrivateProfileString("Calib", "CapFromTopRightX", CapFromTopRightX.ToString(), IniPath);
            NativeMethods.WritePrivateProfileString("Calib", "CapFromTopRightY", CapFromTopRightY.ToString(), IniPath);
            NativeMethods.WritePrivateProfileString("Calib", "PrevFromTopRightX", PrevFromTopRightX.ToString(), IniPath);
            NativeMethods.WritePrivateProfileString("Calib", "PrevFromTopRightY", PrevFromTopRightY.ToString(), IniPath);
            NativeMethods.WritePrivateProfileString("Calib", "NextFromTopRightX", NextFromTopRightX.ToString(), IniPath);
            NativeMethods.WritePrivateProfileString("Calib", "NextFromTopRightY", NextFromTopRightY.ToString(), IniPath);

            SetRegistryWatcher(AutoRunWatcher);
        }

        private const string RUN_REG_KEY = @"Software\Microsoft\Windows\CurrentVersion\Run";
        private const string RUN_VAL_NAME = "ResolveSubHotkeysWatcher";

        public static bool IsRegistryWatcherEnabled()
        {
            try
            {
                using (RegistryKey rk = Registry.CurrentUser.OpenSubKey(RUN_REG_KEY, false))
                {
                    if (rk == null) return false;
                    object v = rk.GetValue(RUN_VAL_NAME);
                    return v != null && v.ToString().Length > 0;
                }
            }
            catch
            {
                return false;
            }
        }

        public static void SetRegistryWatcher(bool enable)
        {
            try
            {
                using (RegistryKey rk = Registry.CurrentUser.OpenSubKey(RUN_REG_KEY, true))
                {
                    if (rk == null) return;
                    if (enable)
                    {
                        string cmd = "\"" + Application.ExecutablePath + "\" --watcher";
                        rk.SetValue(RUN_VAL_NAME, cmd);
                    }
                    else
                    {
                        if (rk.GetValue(RUN_VAL_NAME) != null)
                            rk.DeleteValue(RUN_VAL_NAME, false);
                    }
                }
            }
            catch
            {
            }
        }
    }

    internal enum PendingAction
    {
        None = 0,
        NextSub = 1,
        PrevSub = 2,
        Newline = 3,
        FocusBox = 4,
        ViewerNext = 5,
        ViewerPrev = 6
    }

    internal sealed class MainSettingsForm : Form
    {
        private readonly AppConfig _cfg;
        private readonly bool _launchedAsWatcher;
        private readonly bool _launchedFromResolve;
        private readonly Icon _customIcon;
        private readonly string _viewerIpcFile;
        private float _dpi = 1.0f;
        private int _ipcSeq;

        private NotifyIcon _tray;
        private System.Windows.Forms.Timer _lifeTimer;
        private EventWaitHandle _showPanelEvt;
        private Thread _ipcThread;
        private Thread _uiaWorkerThread;
        private AutoResetEvent _actionWake = new AutoResetEvent(false);
        private readonly object _queueLock = new object();
        private readonly Queue<PendingAction> _actionQueue = new Queue<PendingAction>();

        private IntPtr _hookHandle = IntPtr.Zero;
        private NativeMethods.LowLevelKeyboardProc _hookDelegate;

        private volatile bool _running = true;
        private volatile bool _paused = false;
        private volatile bool _resolveRunning = false;
        private volatile bool _hasSeenResolve = false;
        private volatile bool _resolveIsFg = false;
        private volatile bool _inCaptionBox = false;
        private volatile bool _executingAction = false;
        private volatile IntPtr _resolveHwnd = IntPtr.Zero;
        private volatile int _lastCapCX = 0;
        private volatile int _lastCapCY = 0;

        private volatile bool _physLShift = false;
        private volatile bool _physRShift = false;
        private volatile bool _physLCtrl = false;
        private volatile bool _physRCtrl = false;
        private volatile bool _physLAlt = false;
        private volatile bool _physRAlt = false;
        private volatile bool _physLWin = false;
        private volatile bool _physRWin = false;

        private volatile string _recordingKeyName = null;
        private Dictionary<string, RoundedKeyBadge> _hkBadges = new Dictionary<string, RoundedKeyBadge>();
        private Dictionary<string, KeyBinding> _tempBindings = new Dictionary<string, KeyBinding>();

        private volatile int _calibStep = 0;
        private NativeMethods.POINT _ptCap;
        private NativeMethods.POINT _ptPrev;
        private NativeMethods.POINT _ptNext;
        private Form _calibBanner;
        private Label _calibBannerLbl;
        private System.Windows.Forms.Timer _calibFollowTimer;

        private Label _lblStatus;
        private Label _lblCalib;
        private RoundedCheckBox _chkSelectAll;
        private RoundedCheckBox _chkExitWithResolve;
        private RoundedCheckBox _chkAutoWatcher;
        private RoundedCheckBox _chkShowTray;
        private RoundedStepper _stepDelay;

        private int S(int px)
        {
            return (int)Math.Round(px * _dpi);
        }

        private Font PxFont(float px, FontStyle style)
        {
            return new Font("Microsoft YaHei UI", px * _dpi, style, GraphicsUnit.Pixel);
        }

        private static Icon LoadEmbeddedOrExeIcon()
        {
            try
            {
                Stream s = Assembly.GetExecutingAssembly().GetManifestResourceStream("AppIcon.ico");
                if (s != null)
                {
                    return new Icon(s);
                }
            }
            catch { }
            try
            {
                return Icon.ExtractAssociatedIcon(Application.ExecutablePath) ?? SystemIcons.Application;
            }
            catch
            {
                return SystemIcons.Application;
            }
        }

        public MainSettingsForm(AppConfig cfg, bool watcherMode, bool fromResolve, EventWaitHandle showEvt)
        {
            _cfg = cfg;
            _launchedAsWatcher = watcherMode;
            _launchedFromResolve = fromResolve;
            _showPanelEvt = showEvt;
            _viewerIpcFile = Path.Combine(Path.GetTempPath(), "resolve_subviewer_ipc.txt");
            _ipcSeq = (Environment.TickCount & 0x3FFFFFFF);
            _customIcon = LoadEmbeddedOrExeIcon();

            using (Graphics g = Graphics.FromHwnd(IntPtr.Zero))
            {
                _dpi = Math.Max(1.0f, g.DpiX / 96.0f);
            }

            CloneBindingsToTemp();
            BuildUi();
            SetupTray();

            _hookDelegate = HookCallback;
            UpdateResolveProcessState(true);

            _uiaWorkerThread = new Thread(UiaAndActionLoop);
            _uiaWorkerThread.SetApartmentState(ApartmentState.MTA);
            _uiaWorkerThread.IsBackground = true;
            _uiaWorkerThread.Start();

            if (_showPanelEvt != null)
            {
                _ipcThread = new Thread(IpcWaitLoop);
                _ipcThread.IsBackground = true;
                _ipcThread.Start();
            }

            _lifeTimer = new System.Windows.Forms.Timer();
            _lifeTimer.Interval = 900;
            _lifeTimer.Tick += OnLifeTimerTick;
            _lifeTimer.Start();
        }

        protected override void SetVisibleCore(bool value)
        {
            if ((_launchedAsWatcher || _launchedFromResolve) && !IsHandleCreated)
            {
                CreateHandle();
                base.SetVisibleCore(false);
                return;
            }
            base.SetVisibleCore(value);
        }

        private void CloneBindingsToTemp()
        {
            _tempBindings["next"] = KeyBinding.Parse(_cfg.HkNext.Serialize());
            _tempBindings["prev"] = KeyBinding.Parse(_cfg.HkPrev.Serialize());
            _tempBindings["newline"] = KeyBinding.Parse(_cfg.HkNewline.Serialize());
            _tempBindings["focus"] = KeyBinding.Parse(_cfg.HkFocus.Serialize());
            _tempBindings["panel"] = KeyBinding.Parse(_cfg.HkPanel.Serialize());
        }

        private void BuildUi()
        {
            SetStyle(ControlStyles.OptimizedDoubleBuffer | ControlStyles.AllPaintingInWmPaint, true);
            AutoScaleMode = AutoScaleMode.None;
            Text = "达芬奇字幕快捷键助手 V4.1";
            FormBorderStyle = FormBorderStyle.FixedSingle;
            MaximizeBox = false;
            StartPosition = FormStartPosition.CenterScreen;
            ClientSize = new Size(S(580), S(538));
            BackColor = Color.FromArgb(27, 27, 32);
            ForeColor = Color.FromArgb(228, 228, 234);
            Font = PxFont(13f, FontStyle.Regular);
            Icon = _customIcon;

            // 顶部圆角状态栏
            RoundedCard cardStatus = new RoundedCard();
            cardStatus.Location = new Point(S(16), S(14));
            cardStatus.Size = new Size(S(548), S(38));
            cardStatus.CornerRadius = S(8);
            cardStatus.HeaderTitle = "";
            Controls.Add(cardStatus);

            _lblStatus = new Label();
            _lblStatus.Location = new Point(S(14), S(6));
            _lblStatus.Size = new Size(S(520), S(26));
            _lblStatus.BackColor = Color.Transparent;
            _lblStatus.TextAlign = ContentAlignment.MiddleLeft;
            _lblStatus.Font = PxFont(14f, FontStyle.Bold);
            _lblStatus.ForeColor = Color.FromArgb(78, 201, 176);
            _lblStatus.Text = "● 状态：运行中";
            cardStatus.Controls.Add(_lblStatus);

            // 圆角分组卡片 1：快捷键设置
            RoundedCard cardHk = new RoundedCard();
            cardHk.Location = new Point(S(16), S(62));
            cardHk.Size = new Size(S(548), S(222));
            cardHk.CornerRadius = S(10);
            cardHk.HeaderHeight = S(36);
            cardHk.HeaderFont = PxFont(13f, FontStyle.Bold);
            cardHk.HeaderTitle = "快捷键设置（点「录制」后直接按下按键组合，ESC 取消）";
            Controls.Add(cardHk);

            AddHotkeyRow(cardHk, "next", "下一条字幕 / 下一处搜索：", 46);
            AddHotkeyRow(cardHk, "prev", "上一条字幕 / 上一处搜索：", 80);
            AddHotkeyRow(cardHk, "newline", "插入换行符（字幕框内）：", 114);
            AddHotkeyRow(cardHk, "focus", "一键聚焦字幕框（达芬奇内）：", 148);
            AddHotkeyRow(cardHk, "panel", "呼出 / 隐藏本设置面板：", 182);

            // 圆角分组卡片 2：行为、托盘图标与检查器校准
            RoundedCard cardOpt = new RoundedCard();
            cardOpt.Location = new Point(S(16), S(296));
            cardOpt.Size = new Size(S(548), S(182));
            cardOpt.CornerRadius = S(10);
            cardOpt.HeaderHeight = S(36);
            cardOpt.HeaderFont = PxFont(13f, FontStyle.Bold);
            cardOpt.HeaderTitle = "行为、托盘图标与检查器校准";
            Controls.Add(cardOpt);

            _chkSelectAll = CreateRoundedCheck("切换上下条后自动全选文本", 18, 46, 250, _cfg.AutoSelectAll);
            cardOpt.Controls.Add(_chkSelectAll);

            Label lblDelay = new Label();
            lblDelay.Location = new Point(S(310), S(46));
            lblDelay.Size = new Size(S(96), S(26));
            lblDelay.TextAlign = ContentAlignment.MiddleRight;
            lblDelay.ForeColor = Color.FromArgb(210, 212, 220);
            lblDelay.Text = "切换间隔：";
            cardOpt.Controls.Add(lblDelay);

            _stepDelay = new RoundedStepper();
            _stepDelay.Location = new Point(S(410), S(45));
            _stepDelay.Size = new Size(S(122), S(28));
            _stepDelay.CornerRadius = S(7);
            _stepDelay.Font = PxFont(12.5f, FontStyle.Regular);
            _stepDelay.Value = _cfg.ClickDelayMs;
            cardOpt.Controls.Add(_stepDelay);

            _chkExitWithResolve = CreateRoundedCheck("达芬奇关闭后自动退出本程序", 18, 80, 244, _cfg.ExitWithResolve);
            cardOpt.Controls.Add(_chkExitWithResolve);

            _chkAutoWatcher = CreateRoundedCheck("开机静默守候（随达芬奇自动激活）", 266, 80, 274, _cfg.AutoRunWatcher);
            cardOpt.Controls.Add(_chkAutoWatcher);

            _chkShowTray = CreateRoundedCheck("在任务栏右下角显示托盘图标", 18, 114, 280, _cfg.ShowTrayIcon);
            _chkShowTray.CheckedChanged += (s, e) =>
            {
                _cfg.ShowTrayIcon = _chkShowTray.Checked;
                UpdateTrayVisibility();
            };
            cardOpt.Controls.Add(_chkShowTray);

            _lblCalib = new Label();
            _lblCalib.Location = new Point(S(18), S(144));
            _lblCalib.Size = new Size(S(354), S(28));
            _lblCalib.TextAlign = ContentAlignment.MiddleLeft;
            _lblCalib.ForeColor = Color.FromArgb(255, 213, 126);
            _lblCalib.Text = GetCalibStatusText();
            cardOpt.Controls.Add(_lblCalib);

            RoundedButton btnCalib = CreateRoundedButton(
                "🎯 3秒校准按钮位置", 378, 143, 154, 30,
                Color.FromArgb(58, 48, 26), Color.FromArgb(78, 64, 34), Color.FromArgb(44, 36, 20),
                Color.FromArgb(138, 109, 47), Color.FromArgb(255, 202, 88),
                Color.FromArgb(255, 216, 130)
            );
            btnCalib.Click += (s, e) => StartCalibration();
            cardOpt.Controls.Add(btnCalib);

            // 底部圆角操作按钮栏
            RoundedButton btnSave = CreateRoundedButton(
                "💾 保存并立即生效", 16, 490, 174, 36,
                Color.FromArgb(31, 75, 115), Color.FromArgb(44, 107, 163), Color.FromArgb(22, 55, 84),
                Color.FromArgb(76, 139, 196), Color.FromArgb(130, 200, 255),
                Color.White
            );
            btnSave.CornerRadius = S(8);
            btnSave.Font = PxFont(13.5f, FontStyle.Bold);
            btnSave.Click += (s, e) => SaveConfigFromUi();
            Controls.Add(btnSave);

            RoundedButton btnReset = CreateRoundedButton(
                "↺ 恢复默认", 202, 490, 114, 36,
                Color.FromArgb(40, 41, 48), Color.FromArgb(56, 58, 68), Color.FromArgb(30, 31, 36),
                Color.FromArgb(85, 86, 98), Color.FromArgb(138, 180, 248),
                Color.FromArgb(224, 224, 230)
            );
            btnReset.CornerRadius = S(8);
            btnReset.Click += (s, e) => ResetDefaultHotkeys();
            Controls.Add(btnReset);

            RoundedButton btnPause = CreateRoundedButton(
                "⏯ 暂停/恢复", 328, 490, 114, 36,
                Color.FromArgb(40, 41, 48), Color.FromArgb(56, 58, 68), Color.FromArgb(30, 31, 36),
                Color.FromArgb(85, 86, 98), Color.FromArgb(138, 180, 248),
                Color.FromArgb(224, 224, 230)
            );
            btnPause.CornerRadius = S(8);
            btnPause.Click += (s, e) => TogglePause();
            Controls.Add(btnPause);

            RoundedButton btnMin = CreateRoundedButton(
                "隐藏面板", 454, 490, 110, 36,
                Color.FromArgb(40, 41, 48), Color.FromArgb(56, 58, 68), Color.FromArgb(30, 31, 36),
                Color.FromArgb(85, 86, 98), Color.FromArgb(138, 180, 248),
                Color.FromArgb(224, 224, 230)
            );
            btnMin.CornerRadius = S(8);
            btnMin.Click += (s, e) => HidePanel();
            Controls.Add(btnMin);

            FormClosing += OnMainFormClosing;
        }

        private RoundedCheckBox CreateRoundedCheck(string text, int x, int y, int w, bool isChecked)
        {
            RoundedCheckBox cb = new RoundedCheckBox();
            cb.Location = new Point(S(x), S(y));
            cb.Size = new Size(S(w), S(26));
            cb.BoxSize = S(17);
            cb.BoxRadius = S(5);
            cb.Font = PxFont(13f, FontStyle.Regular);
            cb.Text = text;
            cb.Checked = isChecked;
            return cb;
        }

        private RoundedButton CreateRoundedButton(
            string text, int x, int y, int w, int h,
            Color normalBg, Color hoverBg, Color pressBg,
            Color normalBd, Color hoverBd, Color normalFg)
        {
            RoundedButton b = new RoundedButton();
            b.Text = text;
            b.Location = new Point(S(x), S(y));
            b.Size = new Size(S(w), S(h));
            b.CornerRadius = S(7);
            b.Font = PxFont(13f, FontStyle.Regular);
            b.NormalBack = normalBg;
            b.HoverBack = hoverBg;
            b.PressBack = pressBg;
            b.NormalBorder = normalBd;
            b.HoverBorder = hoverBd;
            b.NormalFore = normalFg;
            b.HoverFore = Color.White;
            return b;
        }

        private void AddHotkeyRow(Control parent, string keyId, string title, int y)
        {
            Label lbl = new Label();
            lbl.Location = new Point(S(18), S(y));
            lbl.Size = new Size(S(206), S(28));
            lbl.TextAlign = ContentAlignment.MiddleLeft;
            lbl.ForeColor = Color.FromArgb(224, 224, 230);
            lbl.Text = title;
            parent.Controls.Add(lbl);

            RoundedKeyBadge badge = new RoundedKeyBadge();
            badge.Location = new Point(S(226), S(y));
            badge.Size = new Size(S(186), S(28));
            badge.CornerRadius = S(7);
            badge.Font = PxFont(13f, FontStyle.Bold);
            badge.Text = _tempBindings[keyId].ToDisplayText();
            string capturedId = keyId;
            badge.Click += (s, e) => BeginRecordHotkey(capturedId);
            parent.Controls.Add(badge);
            _hkBadges[keyId] = badge;

            RoundedButton btnRec = CreateRoundedButton(
                "录制", 420, y, 56, 28,
                Color.FromArgb(46, 50, 60), Color.FromArgb(62, 68, 82), Color.FromArgb(34, 37, 45),
                Color.FromArgb(88, 92, 108), Color.FromArgb(138, 180, 248),
                Color.White
            );
            btnRec.Click += (s, e) => BeginRecordHotkey(capturedId);
            parent.Controls.Add(btnRec);

            RoundedButton btnClr = CreateRoundedButton(
                "清空", 482, y, 50, 28,
                Color.FromArgb(40, 41, 48), Color.FromArgb(56, 58, 68), Color.FromArgb(30, 31, 36),
                Color.FromArgb(78, 80, 92), Color.FromArgb(138, 180, 248),
                Color.FromArgb(185, 188, 198)
            );
            btnClr.Click += (s, e) =>
            {
                _recordingKeyName = null;
                _tempBindings[capturedId] = new KeyBinding();
                _hkBadges[capturedId].IsRecording = false;
                _hkBadges[capturedId].Text = "（未启用）";
                _hkBadges[capturedId].Invalidate();
            };
            parent.Controls.Add(btnClr);
        }

        private void SetupTray()
        {
            ContextMenu menu = new ContextMenu();
            menu.MenuItems.Add("⚙ 打开快捷键设置面板", (s, e) => ShowPanelToFront());
            menu.MenuItems.Add("🎯 3秒校准检查器按钮", (s, e) => StartCalibration());
            menu.MenuItems.Add("-");
            menu.MenuItems.Add("⏯ 暂停 / 恢复快捷键", (s, e) => TogglePause());
            menu.MenuItems.Add("❌ 彻底退出", (s, e) => ExitCleanly());

            _tray = new NotifyIcon();
            _tray.Icon = _customIcon;
            _tray.Text = "达芬奇字幕快捷键助手 V4.1";
            _tray.ContextMenu = menu;
            _tray.DoubleClick += (s, e) => ShowPanelToFront();
            UpdateTrayVisibility();
        }

        private void UpdateTrayVisibility()
        {
            if (_tray == null) return;
            bool shouldShow = _cfg.ShowTrayIcon && (!_launchedAsWatcher || _resolveRunning);
            _tray.Visible = shouldShow;
        }

        private string GetCalibStatusText()
        {
            if (_cfg.Calibrated)
                return "✅ 检查器按钮：已校准（自适应窗口移动/缩放）";
            return "ℹ 检查器按钮：UIA自动识别（建议点右侧3秒校准）";
        }

        private void BeginRecordHotkey(string keyId)
        {
            InstallHookIfNeeded();
            _recordingKeyName = keyId;
            foreach (KeyValuePair<string, RoundedKeyBadge> kv in _hkBadges)
            {
                if (kv.Key == keyId)
                {
                    kv.Value.IsRecording = true;
                    kv.Value.Text = "请按键 (ESC取消)…";
                }
                else
                {
                    kv.Value.IsRecording = false;
                    kv.Value.Text = _tempBindings[kv.Key].ToDisplayText();
                }
                kv.Value.Invalidate();
            }
        }

        private void SaveConfigFromUi()
        {
            _recordingKeyName = null;
            foreach (KeyValuePair<string, RoundedKeyBadge> kv in _hkBadges)
            {
                kv.Value.IsRecording = false;
                kv.Value.Text = _tempBindings[kv.Key].ToDisplayText();
                kv.Value.Invalidate();
            }

            _cfg.HkNext = KeyBinding.Parse(_tempBindings["next"].Serialize());
            _cfg.HkPrev = KeyBinding.Parse(_tempBindings["prev"].Serialize());
            _cfg.HkNewline = KeyBinding.Parse(_tempBindings["newline"].Serialize());
            _cfg.HkFocus = KeyBinding.Parse(_tempBindings["focus"].Serialize());
            _cfg.HkPanel = KeyBinding.Parse(_tempBindings["panel"].Serialize());

            _cfg.AutoSelectAll = _chkSelectAll.Checked;
            _cfg.ClickDelayMs = _stepDelay.Value;
            _cfg.ExitWithResolve = _chkExitWithResolve.Checked;
            _cfg.AutoRunWatcher = _chkAutoWatcher.Checked;
            _cfg.ShowTrayIcon = _chkShowTray.Checked;

            _cfg.Save();
            UpdateTrayVisibility();
            EmitViewerIpc("reload_hotkeys");
            _lblStatus.ForeColor = Color.FromArgb(78, 201, 176);
            _lblStatus.Text = "● 已保存配置并同步至字幕看板！";
        }

        private void ResetDefaultHotkeys()
        {
            _recordingKeyName = null;
            _tempBindings["next"] = KeyBinding.Parse("Enter");
            _tempBindings["prev"] = KeyBinding.Parse("Shift+Enter");
            _tempBindings["newline"] = KeyBinding.Parse("Alt+Enter");
            _tempBindings["focus"] = KeyBinding.Parse("F2");
            _tempBindings["panel"] = KeyBinding.Parse("Ctrl+Alt+S");
            foreach (KeyValuePair<string, RoundedKeyBadge> kv in _hkBadges)
            {
                kv.Value.IsRecording = false;
                kv.Value.Text = _tempBindings[kv.Key].ToDisplayText();
                kv.Value.Invalidate();
            }
            _chkSelectAll.Checked = true;
            _stepDelay.Value = 30;
            SaveConfigFromUi();
        }

        private void TogglePause()
        {
            _paused = !_paused;
            RefreshStatusText();
        }

        private void RefreshStatusText()
        {
            if (_paused)
            {
                _lblStatus.ForeColor = Color.FromArgb(230, 160, 90);
                _lblStatus.Text = "⏸ 状态：已暂停快捷键拦截";
            }
            else if (_resolveRunning)
            {
                _lblStatus.ForeColor = Color.FromArgb(78, 201, 176);
                _lblStatus.Text = "● 状态：已连接 DaVinci Resolve（字幕快捷键就绪）";
            }
            else
            {
                _lblStatus.ForeColor = Color.FromArgb(170, 180, 195);
                _lblStatus.Text = "○ 状态：等待 DaVinci Resolve 启动中…";
            }
        }

        // ─────────────── 随达芬奇自动启停生命周期管理 ───────────────

        private void OnLifeTimerTick(object sender, EventArgs e)
        {
            UpdateResolveProcessState(false);
        }

        private void UpdateResolveProcessState(bool initial)
        {
            Process[] procs = Process.GetProcessesByName("Resolve");
            bool nowRunning = (procs != null && procs.Length > 0);
            if (procs != null)
            {
                foreach (Process p in procs) p.Dispose();
            }

            if (nowRunning)
            {
                _hasSeenResolve = true;
                if (!_resolveRunning || initial)
                {
                    _resolveRunning = true;
                    InstallHookIfNeeded();
                    UpdateTrayVisibility();
                    RefreshStatusText();
                }
            }
            else
            {
                bool wasRunning = _resolveRunning;
                _resolveRunning = false;
                _resolveIsFg = false;
                _inCaptionBox = false;

                if (_hasSeenResolve && _cfg.ExitWithResolve)
                {
                    if (_launchedAsWatcher && _cfg.AutoRunWatcher)
                    {
                        if (_calibStep == 0 && _recordingKeyName == null && !Visible)
                        {
                            UninstallHook();
                            UpdateTrayVisibility();
                        }
                    }
                    else
                    {
                        ExitCleanly();
                        return;
                    }
                }
                else if (initial && !_launchedAsWatcher)
                {
                    InstallHookIfNeeded();
                }

                if (wasRunning || initial)
                {
                    UpdateTrayVisibility();
                    RefreshStatusText();
                }
            }
        }

        private void InstallHookIfNeeded()
        {
            if (_hookHandle != IntPtr.Zero) return;
            using (Process curProcess = Process.GetCurrentProcess())
            using (ProcessModule curModule = curProcess.MainModule)
            {
                IntPtr hMod = NativeMethods.GetModuleHandle(curModule.ModuleName);
                _hookHandle = NativeMethods.SetWindowsHookEx(NativeMethods.WH_KEYBOARD_LL, _hookDelegate, hMod, 0);
            }
        }

        private void UninstallHook()
        {
            if (_hookHandle != IntPtr.Zero)
            {
                NativeMethods.UnhookWindowsHookEx(_hookHandle);
                _hookHandle = IntPtr.Zero;
            }
            _physLShift = _physRShift = _physLCtrl = _physRCtrl = _physLAlt = _physRAlt = _physLWin = _physRWin = false;
        }

        // ─────────────── 3秒 F8 可视化校准向导 ───────────────

        private void StartCalibration()
        {
            InstallHookIfNeeded();
            _calibStep = 1;
            Hide();

            if (_calibBanner == null)
            {
                _calibBanner = new Form();
                _calibBanner.FormBorderStyle = FormBorderStyle.None;
                _calibBanner.TopMost = true;
                _calibBanner.ShowInTaskbar = false;
                _calibBanner.StartPosition = FormStartPosition.Manual;
                _calibBanner.Size = new Size(S(468), S(62));
                _calibBanner.BackColor = Color.FromArgb(28, 36, 48);
                using (GraphicsPath rgnPath = UiDraw.RoundRect(new RectangleF(0, 0, _calibBanner.Width, _calibBanner.Height), S(10)))
                {
                    _calibBanner.Region = new Region(rgnPath);
                }

                _calibBannerLbl = new Label();
                _calibBannerLbl.Dock = DockStyle.Fill;
                _calibBannerLbl.Padding = new Padding(S(12), S(8), S(12), S(8));
                _calibBannerLbl.ForeColor = Color.FromArgb(255, 222, 130);
                _calibBannerLbl.Font = PxFont(13f, FontStyle.Bold);
                _calibBanner.Controls.Add(_calibBannerLbl);

                _calibFollowTimer = new System.Windows.Forms.Timer();
                _calibFollowTimer.Interval = 30;
                _calibFollowTimer.Tick += (s, e) =>
                {
                    if (_calibStep <= 0) return;
                    NativeMethods.POINT pt;
                    NativeMethods.GetCursorPos(out pt);
                    _calibBanner.Location = new Point(pt.X + S(18), pt.Y + S(22));
                };
            }

            UpdateCalibBannerText();
            NativeMethods.POINT initPt;
            NativeMethods.GetCursorPos(out initPt);
            _calibBanner.Location = new Point(initPt.X + S(18), initPt.Y + S(22));
            _calibBanner.Show();
            _calibFollowTimer.Start();
        }

        private void UpdateCalibBannerText()
        {
            if (_calibStep == 1)
                _calibBannerLbl.Text = "【第 1/3 步】鼠标移到达芬奇右上角「字幕输入框」内 → 按 F8\n（按 ESC 取消）";
            else if (_calibStep == 2)
                _calibBannerLbl.Text = "【第 2/3 步】鼠标移到检查器的「◀ 上一条」按钮上 → 按 F8\n（按 ESC 取消）";
            else if (_calibStep == 3)
                _calibBannerLbl.Text = "【第 3/3 步】鼠标移到检查器的「下一条 ▶」按钮上 → 按 F8\n（按 ESC 取消）";
        }

        private void HandleCalibKeyOnUi(int vk)
        {
            if (_calibStep <= 0) return;
            if (vk == NativeMethods.VK_ESCAPE)
            {
                FinishCalibration(false);
                return;
            }
            if (vk == NativeMethods.VK_F8)
            {
                NativeMethods.POINT pt;
                NativeMethods.GetCursorPos(out pt);
                if (_calibStep == 1)
                {
                    _ptCap = pt;
                    _calibStep = 2;
                    UpdateCalibBannerText();
                }
                else if (_calibStep == 2)
                {
                    _ptPrev = pt;
                    _calibStep = 3;
                    UpdateCalibBannerText();
                }
                else if (_calibStep == 3)
                {
                    _ptNext = pt;
                    FinishCalibration(true);
                }
            }
        }

        private void FinishCalibration(bool save)
        {
            _calibStep = 0;
            if (_calibFollowTimer != null) _calibFollowTimer.Stop();
            if (_calibBanner != null) _calibBanner.Hide();

            if (save)
            {
                IntPtr rHwnd = FindResolveMainWindow();
                if (rHwnd != IntPtr.Zero)
                {
                    NativeMethods.RECT rc;
                    if (NativeMethods.GetWindowRect(rHwnd, out rc))
                    {
                        int winRight = rc.Right;
                        _cfg.CapFromTopRightX = _ptCap.X - winRight;
                        _cfg.CapFromTopRightY = _ptCap.Y - rc.Top;
                        _cfg.PrevFromTopRightX = _ptPrev.X - winRight;
                        _cfg.PrevFromTopRightY = _ptPrev.Y - rc.Top;
                        _cfg.NextFromTopRightX = _ptNext.X - winRight;
                        _cfg.NextFromTopRightY = _ptNext.Y - rc.Top;
                        _cfg.Calibrated = true;
                        _cfg.Save();
                    }
                }
                _lblCalib.Text = GetCalibStatusText();
                _lblStatus.Text = "🎉 校准已完成！现在点进达芬奇字幕框即可直接按键切条。";
            }
            ShowPanelToFront();
        }

        private static IntPtr FindResolveMainWindow()
        {
            Process[] procs = Process.GetProcessesByName("Resolve");
            IntPtr found = IntPtr.Zero;
            if (procs != null)
            {
                foreach (Process p in procs)
                {
                    if (found == IntPtr.Zero && p.MainWindowHandle != IntPtr.Zero)
                        found = p.MainWindowHandle;
                    p.Dispose();
                }
            }
            return found;
        }

        // ─────────────── 极速低级键盘钩子 ───────────────

        private static bool IsOsKeyDown(int vk)
        {
            return (NativeMethods.GetAsyncKeyState(vk) & 0x8000) != 0;
        }

        private static bool IsModifierVk(int vk)
        {
            return vk == NativeMethods.VK_SHIFT || vk == NativeMethods.VK_LSHIFT || vk == NativeMethods.VK_RSHIFT
                || vk == NativeMethods.VK_CONTROL || vk == NativeMethods.VK_LCONTROL || vk == NativeMethods.VK_RCONTROL
                || vk == NativeMethods.VK_MENU || vk == NativeMethods.VK_LMENU || vk == NativeMethods.VK_RMENU
                || vk == NativeMethods.VK_LWIN || vk == NativeMethods.VK_RWIN;
        }

        private void UpdatePhysicalModifier(int vk, bool down)
        {
            if (vk == NativeMethods.VK_LSHIFT || vk == NativeMethods.VK_SHIFT) _physLShift = down;
            else if (vk == NativeMethods.VK_RSHIFT) _physRShift = down;
            else if (vk == NativeMethods.VK_LCONTROL || vk == NativeMethods.VK_CONTROL) _physLCtrl = down;
            else if (vk == NativeMethods.VK_RCONTROL) _physRCtrl = down;
            else if (vk == NativeMethods.VK_LMENU || vk == NativeMethods.VK_MENU) _physLAlt = down;
            else if (vk == NativeMethods.VK_RMENU) _physRAlt = down;
            else if (vk == NativeMethods.VK_LWIN) _physLWin = down;
            else if (vk == NativeMethods.VK_RWIN) _physRWin = down;
        }

        private void EnqueueAction(PendingAction act)
        {
            lock (_queueLock)
            {
                if (_actionQueue.Count < 8)
                    _actionQueue.Enqueue(act);
            }
            _actionWake.Set();
        }

        private static bool IsSubViewerWindowForeground()
        {
            IntPtr fg = NativeMethods.GetForegroundWindow();
            if (fg == IntPtr.Zero) return false;
            StringBuilder sb = new StringBuilder(128);
            int len = NativeMethods.GetWindowText(fg, sb, 128);
            if (len <= 0) return false;
            return sb.ToString().StartsWith("字幕实时看板", StringComparison.Ordinal);
        }

        private IntPtr HookCallback(int nCode, IntPtr wParam, IntPtr lParam)
        {
            if (nCode >= 0)
            {
                bool isDown = (wParam == (IntPtr)NativeMethods.WM_KEYDOWN || wParam == (IntPtr)NativeMethods.WM_SYSKEYDOWN);
                bool isUp = (wParam == (IntPtr)NativeMethods.WM_KEYUP || wParam == (IntPtr)NativeMethods.WM_SYSKEYUP);

                if (isDown || isUp)
                {
                    NativeMethods.KBDLLHOOKSTRUCT kb = (NativeMethods.KBDLLHOOKSTRUCT)Marshal.PtrToStructure(lParam, typeof(NativeMethods.KBDLLHOOKSTRUCT));

                    if ((kb.flags & NativeMethods.LLKHF_INJECTED) != 0)
                        return NativeMethods.CallNextHookEx(_hookHandle, nCode, wParam, lParam);

                    int vk = (int)kb.vkCode;
                    if (IsModifierVk(vk))
                    {
                        UpdatePhysicalModifier(vk, isDown);
                        return NativeMethods.CallNextHookEx(_hookHandle, nCode, wParam, lParam);
                    }

                    if (!isDown)
                        return NativeMethods.CallNextHookEx(_hookHandle, nCode, wParam, lParam);

                    if (!_executingAction)
                    {
                        if ((_physLShift || _physRShift) && !IsOsKeyDown(NativeMethods.VK_SHIFT) && !IsOsKeyDown(NativeMethods.VK_LSHIFT) && !IsOsKeyDown(NativeMethods.VK_RSHIFT))
                            _physLShift = _physRShift = false;
                        if ((_physLCtrl || _physRCtrl) && !IsOsKeyDown(NativeMethods.VK_CONTROL) && !IsOsKeyDown(NativeMethods.VK_LCONTROL) && !IsOsKeyDown(NativeMethods.VK_RCONTROL))
                            _physLCtrl = _physRCtrl = false;
                        if ((_physLAlt || _physRAlt) && !IsOsKeyDown(NativeMethods.VK_MENU) && !IsOsKeyDown(NativeMethods.VK_LMENU) && !IsOsKeyDown(NativeMethods.VK_RMENU))
                            _physLAlt = _physRAlt = false;
                    }

                    bool shift = _physLShift || _physRShift || IsOsKeyDown(NativeMethods.VK_SHIFT);
                    bool ctrl = _physLCtrl || _physRCtrl || IsOsKeyDown(NativeMethods.VK_CONTROL);
                    bool alt = _physLAlt || _physRAlt || IsOsKeyDown(NativeMethods.VK_MENU);
                    bool win = _physLWin || _physRWin || IsOsKeyDown(NativeMethods.VK_LWIN) || IsOsKeyDown(NativeMethods.VK_RWIN);

                    if (_calibStep > 0 && (vk == NativeMethods.VK_F8 || vk == NativeMethods.VK_ESCAPE))
                    {
                        BeginInvoke(new Action<int>(HandleCalibKeyOnUi), vk);
                        return (IntPtr)1;
                    }

                    string recId = _recordingKeyName;
                    if (recId != null)
                    {
                        _recordingKeyName = null;
                        BeginInvoke(new Action(() =>
                        {
                            _hkBadges[recId].IsRecording = false;
                            if (vk == NativeMethods.VK_ESCAPE && !ctrl && !alt && !shift && !win)
                            {
                                _hkBadges[recId].Text = _tempBindings[recId].ToDisplayText();
                            }
                            else
                            {
                                KeyBinding nb = new KeyBinding();
                                nb.Ctrl = ctrl; nb.Alt = alt; nb.Shift = shift; nb.Win = win; nb.Vk = vk;
                                _tempBindings[recId] = nb;
                                _hkBadges[recId].Text = nb.ToDisplayText();
                            }
                            _hkBadges[recId].Invalidate();
                        }));
                        return (IntPtr)1;
                    }

                    if (_cfg.HkPanel.Matches(ctrl, alt, shift, win, vk))
                    {
                        BeginInvoke(new Action(TogglePanelVisibility));
                        return (IntPtr)1;
                    }

                    if (_paused)
                        return NativeMethods.CallNextHookEx(_hookHandle, nCode, wParam, lParam);

                    if (_cfg.HkNext.Matches(ctrl, alt, shift, win, vk) && IsSubViewerWindowForeground())
                    {
                        EnqueueAction(PendingAction.ViewerNext);
                        return (IntPtr)1;
                    }
                    if (_cfg.HkPrev.Matches(ctrl, alt, shift, win, vk) && IsSubViewerWindowForeground())
                    {
                        EnqueueAction(PendingAction.ViewerPrev);
                        return (IntPtr)1;
                    }

                    if (_resolveRunning && (_resolveIsFg || _cfg.HkFocus.Matches(ctrl, alt, shift, win, vk)))
                    {
                        if (_cfg.HkFocus.Matches(ctrl, alt, shift, win, vk) && IsResolveCurrentlyForeground())
                        {
                            EnqueueAction(PendingAction.FocusBox);
                            return (IntPtr)1;
                        }

                        if (_resolveIsFg && _inCaptionBox)
                        {
                            if (_cfg.HkNext.Matches(ctrl, alt, shift, win, vk))
                            {
                                EnqueueAction(PendingAction.NextSub);
                                return (IntPtr)1;
                            }
                            if (_cfg.HkPrev.Matches(ctrl, alt, shift, win, vk))
                            {
                                EnqueueAction(PendingAction.PrevSub);
                                return (IntPtr)1;
                            }
                            if (_cfg.HkNewline.Matches(ctrl, alt, shift, win, vk))
                            {
                                EnqueueAction(PendingAction.Newline);
                                return (IntPtr)1;
                            }
                        }
                        else if (_resolveIsFg && !_inCaptionBox)
                        {
                            _actionWake.Set();
                        }
                    }
                }
            }
            return NativeMethods.CallNextHookEx(_hookHandle, nCode, wParam, lParam);
        }

        private bool IsResolveCurrentlyForeground()
        {
            IntPtr fg = NativeMethods.GetForegroundWindow();
            if (fg == IntPtr.Zero) return false;
            uint pid;
            NativeMethods.GetWindowThreadProcessId(fg, out pid);
            try
            {
                using (Process p = Process.GetProcessById((int)pid))
                {
                    if (string.Equals(p.ProcessName, "Resolve", StringComparison.OrdinalIgnoreCase))
                    {
                        _resolveHwnd = fg;
                        _resolveIsFg = true;
                        return true;
                    }
                }
            }
            catch { }
            return false;
        }

        // ─────────────── 后台 MTA 线程：UIA 检测与动作执行 ───────────────

        private void EmitViewerIpc(string cmd)
        {
            try
            {
                int seq = Interlocked.Increment(ref _ipcSeq);
                string line = seq.ToString() + "|" + cmd + "\n";
                File.WriteAllText(_viewerIpcFile, line, new UTF8Encoding(false));
            }
            catch { }
        }

        private void UiaAndActionLoop()
        {
            while (_running)
            {
                int waitMs = !_resolveRunning ? 600 : (_resolveIsFg ? 75 : 220);
                _actionWake.WaitOne(waitMs);
                if (!_running) break;

                while (true)
                {
                    PendingAction act = PendingAction.None;
                    lock (_queueLock)
                    {
                        if (_actionQueue.Count > 0)
                            act = _actionQueue.Dequeue();
                    }
                    if (act == PendingAction.None) break;

                    _executingAction = true;
                    try
                    {
                        ExecutePendingAction(act);
                    }
                    finally
                    {
                        _executingAction = false;
                    }
                }

                if (_resolveRunning && !_paused)
                {
                    RefreshForegroundAndCaptionState();
                }
                else
                {
                    _resolveIsFg = false;
                    _inCaptionBox = false;
                }
            }
        }

        private void RefreshForegroundAndCaptionState()
        {
            IntPtr fg = NativeMethods.GetForegroundWindow();
            if (fg == IntPtr.Zero)
            {
                _resolveIsFg = false;
                _inCaptionBox = false;
                return;
            }

            uint pid;
            NativeMethods.GetWindowThreadProcessId(fg, out pid);
            bool isResolve = false;
            try
            {
                using (Process p = Process.GetProcessById((int)pid))
                {
                    isResolve = string.Equals(p.ProcessName, "Resolve", StringComparison.OrdinalIgnoreCase);
                }
            }
            catch
            {
                isResolve = false;
            }

            _resolveIsFg = isResolve;
            if (!isResolve)
            {
                _inCaptionBox = false;
                return;
            }

            _resolveHwnd = fg;
            try
            {
                AutomationElement foc = AutomationElement.FocusedElement;
                if (foc == null)
                {
                    _inCaptionBox = false;
                    return;
                }
                ControlType ct = foc.Current.ControlType;
                if (ct != ControlType.Edit && ct != ControlType.Document)
                {
                    _inCaptionBox = false;
                    return;
                }

                System.Windows.Rect b = foc.Current.BoundingRectangle;
                if (b.IsEmpty || b.Width < 50 || b.Height < 24)
                {
                    _inCaptionBox = false;
                    return;
                }

                int cx = (int)(b.Left + b.Width / 2.0);
                int cy = (int)(b.Top + b.Height / 2.0);

                NativeMethods.RECT wrc;
                if (!NativeMethods.GetWindowRect(fg, out wrc))
                {
                    _inCaptionBox = false;
                    return;
                }
                int winW = Math.Max(1, wrc.Right - wrc.Left);

                bool matched = false;
                if (_cfg.Calibrated)
                {
                    int expX = wrc.Right + _cfg.CapFromTopRightX;
                    int expY = wrc.Top + _cfg.CapFromTopRightY;
                    if (Math.Abs(cx - expX) < 180 && Math.Abs(cy - expY) < 180)
                        matched = true;
                }
                if (!matched)
                {
                    if (cx >= wrc.Left + winW * 0.48 && b.Width >= 80 && b.Height >= 36)
                        matched = true;
                }

                _inCaptionBox = matched;
                if (matched)
                {
                    _lastCapCX = cx;
                    _lastCapCY = cy;
                }
            }
            catch
            {
                _inCaptionBox = false;
            }
        }

        private void ExecutePendingAction(PendingAction act)
        {
            try
            {
                if (act == PendingAction.ViewerNext || act == PendingAction.ViewerPrev)
                {
                    bool inSearchEdit = false;
                    try
                    {
                        AutomationElement foc = AutomationElement.FocusedElement;
                        if (foc != null && foc.Current.ControlType == ControlType.Edit)
                            inSearchEdit = true;
                    }
                    catch { }

                    if (inSearchEdit)
                        EmitViewerIpc(act == PendingAction.ViewerNext ? "search_next" : "search_prev");
                    else
                        EmitViewerIpc(act == PendingAction.ViewerNext ? "sub_next" : "sub_prev");
                    return;
                }

                if (act == PendingAction.Newline)
                {
                    ReleaseAllModifiers();
                    SendCleanEnterKey();
                    RestoreHeldPhysicalModifiers();
                    return;
                }

                IntPtr hwnd = _resolveHwnd;
                if (hwnd == IntPtr.Zero) hwnd = NativeMethods.GetForegroundWindow();
                NativeMethods.RECT wrc;
                if (!NativeMethods.GetWindowRect(hwnd, out wrc)) return;

                if (act == PendingAction.FocusBox)
                {
                    int tx = 0, ty = 0;
                    if (_cfg.Calibrated)
                    {
                        tx = wrc.Right + _cfg.CapFromTopRightX;
                        ty = wrc.Top + _cfg.CapFromTopRightY;
                    }
                    else if (_lastCapCX > 0 && _lastCapCY > 0)
                    {
                        tx = _lastCapCX;
                        ty = _lastCapCY;
                    }
                    else
                    {
                        BeginInvoke(new Action(ShowPanelToFront));
                        return;
                    }

                    NativeMethods.POINT orig;
                    NativeMethods.GetCursorPos(out orig);
                    ReleaseAllModifiers();
                    ClickScreenPoint(tx, ty);
                    NativeMethods.SetCursorPos(orig.X, orig.Y);
                    if (_cfg.AutoSelectAll)
                    {
                        Thread.Sleep(15);
                        SendCtrlA();
                    }
                    RestoreHeldPhysicalModifiers();
                    RefreshForegroundAndCaptionState();
                    return;
                }

                int dir = (act == PendingAction.NextSub) ? 1 : -1;
                int capX = _lastCapCX;
                int capY = _lastCapCY;
                int btnX = 0, btnY = 0;
                bool found = false;

                if (_cfg.Calibrated)
                {
                    if (dir > 0)
                    {
                        btnX = wrc.Right + _cfg.NextFromTopRightX;
                        btnY = wrc.Top + _cfg.NextFromTopRightY;
                    }
                    else
                    {
                        btnX = wrc.Right + _cfg.PrevFromTopRightX;
                        btnY = wrc.Top + _cfg.PrevFromTopRightY;
                    }
                    if (capX <= 0 || capY <= 0)
                    {
                        capX = wrc.Right + _cfg.CapFromTopRightX;
                        capY = wrc.Top + _cfg.CapFromTopRightY;
                    }
                    found = true;
                }
                else
                {
                    found = TryFindNavButtonViaUia(dir, out btnX, out btnY, ref capX, ref capY);
                }

                if (!found)
                {
                    BeginInvoke(new Action(() =>
                    {
                        _lblStatus.ForeColor = Color.FromArgb(255, 213, 126);
                        _lblStatus.Text = "🎯 请先点一次下方【3秒校准按钮位置】指认检查器的上/下一条按钮";
                        ShowPanelToFront();
                    }));
                    return;
                }

                NativeMethods.POINT savedMouse;
                NativeMethods.GetCursorPos(out savedMouse);
                ReleaseAllModifiers();
                ClickScreenPoint(btnX, btnY);
                Thread.Sleep(_cfg.ClickDelayMs);
                ClickScreenPoint(capX, capY);
                NativeMethods.SetCursorPos(savedMouse.X, savedMouse.Y);

                if (_cfg.AutoSelectAll)
                {
                    Thread.Sleep(12);
                    SendCtrlA();
                }

                RestoreHeldPhysicalModifiers();
                EmitViewerIpc(dir > 0 ? "resolve_nav_next" : "resolve_nav_prev");
            }
            catch
            {
                try { RestoreHeldPhysicalModifiers(); } catch { }
            }
        }

        private void RestoreHeldPhysicalModifiers()
        {
            List<NativeMethods.INPUT> restore = new List<NativeMethods.INPUT>();
            if (_physLShift) restore.Add(MakeKey((ushort)NativeMethods.VK_LSHIFT, false));
            if (_physRShift) restore.Add(MakeKey((ushort)NativeMethods.VK_RSHIFT, false));
            if (_physLCtrl) restore.Add(MakeKey((ushort)NativeMethods.VK_LCONTROL, false));
            if (_physRCtrl) restore.Add(MakeKey((ushort)NativeMethods.VK_RCONTROL, false));
            if (_physLAlt) restore.Add(MakeKey((ushort)NativeMethods.VK_LMENU, false));
            if (_physRAlt) restore.Add(MakeKey((ushort)NativeMethods.VK_RMENU, false));
            if (restore.Count > 0)
            {
                NativeMethods.INPUT[] arr = restore.ToArray();
                NativeMethods.SendInput((uint)arr.Length, arr, Marshal.SizeOf(typeof(NativeMethods.INPUT)));
            }
        }

        private bool TryFindNavButtonViaUia(int dir, out int btnX, out int btnY, ref int capX, ref int capY)
        {
            btnX = 0; btnY = 0;
            try
            {
                AutomationElement foc = AutomationElement.FocusedElement;
                if (foc == null) return false;
                System.Windows.Rect capRect = foc.Current.BoundingRectangle;
                if (!capRect.IsEmpty)
                {
                    capX = (int)(capRect.Left + capRect.Width / 2.0);
                    capY = (int)(capRect.Top + capRect.Height / 2.0);
                }

                AutomationElement container = foc;
                TreeWalker walker = TreeWalker.ControlViewWalker;
                for (int k = 0; k < 3; k++)
                {
                    AutomationElement p = walker.GetParent(container);
                    if (p == null) break;
                    container = p;
                }

                Condition btnCond = new PropertyCondition(AutomationElement.ControlTypeProperty, ControlType.Button);
                AutomationElementCollection btns = container.FindAll(TreeScope.Descendants, btnCond);
                if (btns == null || btns.Count == 0) return false;

                List<System.Windows.Rect> smallBtns = new List<System.Windows.Rect>();
                for (int i = 0; i < btns.Count; i++)
                {
                    AutomationElement b = btns[i];
                    System.Windows.Rect r = b.Current.BoundingRectangle;
                    if (r.IsEmpty || r.Width < 12 || r.Width > 110 || r.Height < 12 || r.Height > 50)
                        continue;
                    string nm = ((b.Current.Name ?? "") + " " + (b.Current.HelpText ?? "")).ToLowerInvariant();
                    if (dir > 0 && (nm.Contains("next") || nm.Contains("下一") || nm.Contains("向后")))
                    {
                        btnX = (int)(r.Left + r.Width / 2.0);
                        btnY = (int)(r.Top + r.Height / 2.0);
                        return true;
                    }
                    if (dir < 0 && (nm.Contains("prev") || nm.Contains("上一") || nm.Contains("向前")))
                    {
                        btnX = (int)(r.Left + r.Width / 2.0);
                        btnY = (int)(r.Top + r.Height / 2.0);
                        return true;
                    }
                    smallBtns.Add(r);
                }

                double bestDist = 999999;
                for (int i = 0; i < smallBtns.Count; i++)
                {
                    System.Windows.Rect r1 = smallBtns[i];
                    for (int j = 0; j < smallBtns.Count; j++)
                    {
                        if (i == j) continue;
                        System.Windows.Rect r2 = smallBtns[j];
                        if (Math.Abs(r1.Top - r2.Top) <= 4
                            && Math.Abs(r1.Height - r2.Height) <= 4
                            && r1.Width <= 65 && r2.Width <= 65
                            && r2.Left >= r1.Right - 2 && (r2.Left - r1.Right) <= 24)
                        {
                            double distY = Math.Min(Math.Abs(r1.Top - capRect.Bottom), Math.Abs(capRect.Top - r1.Bottom));
                            if (distY < 260 && distY < bestDist)
                            {
                                bestDist = distY;
                                System.Windows.Rect chosen = (dir < 0) ? r1 : r2;
                                btnX = (int)(chosen.Left + chosen.Width / 2.0);
                                btnY = (int)(chosen.Top + chosen.Height / 2.0);
                            }
                        }
                    }
                }
                return bestDist < 999999;
            }
            catch
            {
                return false;
            }
        }

        private static NativeMethods.INPUT MakeKey(ushort vk, bool up)
        {
            NativeMethods.INPUT inp = new NativeMethods.INPUT();
            inp.type = NativeMethods.INPUT_KEYBOARD;
            inp.u.ki.wVk = vk;
            inp.u.ki.dwFlags = up ? NativeMethods.KEYEVENTF_KEYUP : 0;
            return inp;
        }

        private static void ReleaseAllModifiers()
        {
            NativeMethods.INPUT[] arr = new NativeMethods.INPUT[]
            {
                MakeKey((ushort)NativeMethods.VK_LSHIFT, true),
                MakeKey((ushort)NativeMethods.VK_RSHIFT, true),
                MakeKey((ushort)NativeMethods.VK_LMENU, true),
                MakeKey((ushort)NativeMethods.VK_RMENU, true),
                MakeKey((ushort)NativeMethods.VK_LCONTROL, true),
                MakeKey((ushort)NativeMethods.VK_RCONTROL, true)
            };
            NativeMethods.SendInput((uint)arr.Length, arr, Marshal.SizeOf(typeof(NativeMethods.INPUT)));
        }

        private static void SendCleanEnterKey()
        {
            NativeMethods.INPUT[] arr = new NativeMethods.INPUT[]
            {
                MakeKey((ushort)NativeMethods.VK_RETURN, false),
                MakeKey((ushort)NativeMethods.VK_RETURN, true)
            };
            NativeMethods.SendInput((uint)arr.Length, arr, Marshal.SizeOf(typeof(NativeMethods.INPUT)));
        }

        private static void SendCtrlA()
        {
            NativeMethods.INPUT[] arr = new NativeMethods.INPUT[]
            {
                MakeKey((ushort)NativeMethods.VK_CONTROL, false),
                MakeKey((ushort)NativeMethods.VK_A, false),
                MakeKey((ushort)NativeMethods.VK_A, true),
                MakeKey((ushort)NativeMethods.VK_CONTROL, true)
            };
            NativeMethods.SendInput((uint)arr.Length, arr, Marshal.SizeOf(typeof(NativeMethods.INPUT)));
        }

        private static void ClickScreenPoint(int x, int y)
        {
            NativeMethods.SetCursorPos(x, y);
            NativeMethods.INPUT[] arr = new NativeMethods.INPUT[2];
            arr[0].type = NativeMethods.INPUT_MOUSE;
            arr[0].u.mi.dwFlags = NativeMethods.MOUSEEVENTF_LEFTDOWN;
            arr[1].type = NativeMethods.INPUT_MOUSE;
            arr[1].u.mi.dwFlags = NativeMethods.MOUSEEVENTF_LEFTUP;
            NativeMethods.SendInput(2, arr, Marshal.SizeOf(typeof(NativeMethods.INPUT)));
        }

        // ─────────────── 进程间唤醒与面板显隐 ───────────────

        private void IpcWaitLoop()
        {
            while (_running)
            {
                if (_showPanelEvt.WaitOne(500))
                {
                    if (!_running) break;
                    try { BeginInvoke(new Action(ShowPanelToFront)); } catch { }
                }
            }
        }

        private void ShowPanelToFront()
        {
            UpdateTrayVisibility();
            RefreshStatusText();
            Show();
            WindowState = FormWindowState.Normal;
            Activate();
        }

        private void HidePanel()
        {
            UpdateTrayVisibility();
            Hide();
        }

        private void TogglePanelVisibility()
        {
            if (Visible && WindowState != FormWindowState.Minimized)
                HidePanel();
            else
                ShowPanelToFront();
        }

        private void OnMainFormClosing(object sender, FormClosingEventArgs e)
        {
            if (e.CloseReason == CloseReason.UserClosing && _running)
            {
                e.Cancel = true;
                HidePanel();
            }
        }

        private void ExitCleanly()
        {
            _running = false;
            _actionWake.Set();
            UninstallHook();
            if (_lifeTimer != null) _lifeTimer.Stop();
            if (_tray != null)
            {
                _tray.Visible = false;
                _tray.Dispose();
            }
            Application.Exit();
        }
    }

    internal static class Program
    {
        private const string MUTEX_NAME = @"Local\ResolveSubHotkeys_SingleInstance_V41";
        private const string SHOW_EVT_NAME = @"Local\ResolveSubHotkeys_ShowPanel_V41";

        [STAThread]
        public static int Main(string[] args)
        {
            if (args != null && args.Length >= 5 && string.Equals(args[0], "--fill-gaps", StringComparison.OrdinalIgnoreCase))
            {
                return DrtGapFiller.Run(args[1], args[2], args[3], args[4]);
            }

            NativeMethods.SetProcessDPIAware();
            Application.EnableVisualStyles();
            Application.SetCompatibleTextRenderingDefault(false);

            bool watcherMode = false;
            bool fromResolve = false;
            bool forceShowPanel = false;
            if (args != null)
            {
                foreach (string a in args)
                {
                    if (string.Equals(a, "--watcher", StringComparison.OrdinalIgnoreCase))
                        watcherMode = true;
                    else if (string.Equals(a, "--from-resolve", StringComparison.OrdinalIgnoreCase))
                        fromResolve = true;
                    else if (string.Equals(a, "--show-panel", StringComparison.OrdinalIgnoreCase))
                        forceShowPanel = true;
                }
            }

            bool createdNew;
            using (Mutex mtx = new Mutex(true, MUTEX_NAME, out createdNew))
            {
                EventWaitHandle showEvt = new EventWaitHandle(false, EventResetMode.AutoReset, SHOW_EVT_NAME);
                if (!createdNew)
                {
                    if (!watcherMode && (!fromResolve || forceShowPanel))
                    {
                        showEvt.Set();
                    }
                    return 0;
                }

                string iniPath = Path.Combine(AppDomain.CurrentDomain.BaseDirectory, "ResolveSubHotkeys.ini");
                AppConfig cfg = new AppConfig(iniPath);
                MainSettingsForm form = new MainSettingsForm(cfg, watcherMode, fromResolve && !forceShowPanel, showEvt);
                Application.Run(form);
                return 0;
            }
        }
    }
}
