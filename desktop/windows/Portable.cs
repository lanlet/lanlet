// Per-user launcher for the offline desktop distribution. The payload and its
// file inventory are assembly resources inside the PE's Authenticode boundary.
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.IO.Compression;
using System.Linq;
using System.Reflection;
using System.Runtime.InteropServices;
using System.Security.Cryptography;
using System.Text;
using System.Text.RegularExpressions;
using System.Windows.Forms;

[assembly: AssemblyTitle("Lanlet")]
[assembly: AssemblyProduct("Lanlet")]
[assembly: AssemblyCompany("Lanlet")]
[assembly: AssemblyDescription("Lanlet desktop portable launcher")]

internal static class Portable {
    static readonly Assembly App = Assembly.GetExecutingAssembly();
    [DllImport("user32.dll", SetLastError=true)]
    static extern bool AllowSetForegroundWindow(uint processId);

    static string Hash(Stream stream) {
        using (var sha = SHA256.Create())
            return BitConverter.ToString(sha.ComputeHash(stream)).Replace("-", "").ToLowerInvariant();
    }

    static Dictionary<string, string> ReadInventory(out string identity) {
        var files = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
        using (var stream = App.GetManifestResourceStream("Lanlet.Files")) {
            identity = Hash(stream);
            stream.Position = 0;
            using (var reader = new StreamReader(stream, Encoding.ASCII)) {
                string line;
                while ((line = reader.ReadLine()) != null) {
                    // The builder controls every on-disk name, including numbered pack archives.
                    var match = Regex.Match(line, @"^([a-f0-9]{64})  ([A-Za-z0-9][A-Za-z0-9._-]*(?:/[A-Za-z0-9][A-Za-z0-9._-]*)*)$");
                    if (!match.Success) throw new InvalidDataException("Invalid embedded file inventory.");
                    files.Add(match.Groups[2].Value, match.Groups[1].Value);
                }
            }
        }
        if (!files.ContainsKey("Lanlet.Tray.exe")) throw new InvalidDataException("Missing Lanlet tray.");
        return files;
    }

    static bool IsLink(FileSystemInfo item) {
        return (item.Attributes & FileAttributes.ReparsePoint) != 0;
    }

    // Enumerate before descending, so unexpected DLLs, directories and junctions
    // cannot be silently reused. Recheck every cached executable and asset.
    static bool Verify(DirectoryInfo root, Dictionary<string, string> files) {
        if (IsLink(root)) return false;
        var pending = new Stack<DirectoryInfo>();
        var remaining = new HashSet<string>(files.Keys, StringComparer.OrdinalIgnoreCase);
        pending.Push(root);
        while (pending.Count != 0) {
            foreach (var item in pending.Pop().EnumerateFileSystemInfos()) {
                if (IsLink(item)) return false;
                string name = item.FullName.Substring(root.FullName.Length + 1).Replace('\\', '/');
                var directory = item as DirectoryInfo;
                if (directory != null) {
                    if (!files.Keys.Any(p => p.StartsWith(name + "/", StringComparison.OrdinalIgnoreCase))) return false;
                    pending.Push(directory);
                } else {
                    if (!remaining.Remove(name)) return false;
                    using (var stream = File.OpenRead(item.FullName))
                        if (Hash(stream) != files[name]) return false;
                }
            }
        }
        return remaining.Count == 0;
    }

    static bool CanReuse(string path, Dictionary<string, string> files) {
        try { return Verify(new DirectoryInfo(path), files); }
        catch (IOException) { return false; }
        catch (UnauthorizedAccessException) { return false; }
    }

    static void Extract(string stage, Dictionary<string, string> files) {
        Directory.CreateDirectory(stage);
        using (var stream = App.GetManifestResourceStream("Lanlet.Payload"))
        using (var zip = new ZipArchive(stream, ZipArchiveMode.Read)) {
            foreach (var entry in zip.Entries) {
                if (!files.ContainsKey(entry.FullName)) throw new InvalidDataException("Unexpected embedded file.");
                string path = Path.Combine(stage, entry.FullName.Replace('/', Path.DirectorySeparatorChar));
                Directory.CreateDirectory(Path.GetDirectoryName(path));
                using (var input = entry.Open())
                using (var output = new FileStream(path, FileMode.CreateNew, FileAccess.Write, FileShare.None))
                    input.CopyTo(output);
            }
        }
        if (!Verify(new DirectoryInfo(stage), files))
            throw new InvalidDataException("Lanlet's embedded files failed verification.");
    }

    static string Prepare() {
        string identity;
        var files = ReadInventory(out identity);
        string local = Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData);
        if (string.IsNullOrEmpty(local)) throw new IOException("Local AppData is unavailable.");
        var parent = Directory.CreateDirectory(Path.Combine(local, "LanletRuntime"));
        if (IsLink(parent)) throw new IOException("LanletRuntime must be a regular directory.");
        string version = App.GetName().Version.ToString();
        string prefix = Path.Combine(parent.FullName, version + "-" + identity.Substring(0, 24));
        string stage = null;
        try {
            // Existing generations are immutable. If damaged, build a clean
            // generation without deleting a user's files or replacing running code.
            for (int generation = 0; ; generation++) {
                string target = generation == 0 ? prefix : prefix + "-" + generation;
                if (Directory.Exists(target)) {
                    if (CanReuse(target, files)) return target;
                    continue;
                }
                if (File.Exists(target)) continue;
                if (stage == null) {
                    stage = Path.Combine(parent.FullName, ".staging-" + Guid.NewGuid().ToString("N"));
                    Extract(stage, files);
                }
                try {
                    Directory.Move(stage, target);
                    stage = null;
                    return target;
                } catch (IOException) {
                    // A concurrent first launch can publish the same generation.
                    if (!Directory.Exists(target)) throw;
                    if (CanReuse(target, files)) return target;
                }
            }
        } finally {
            if (stage != null && Directory.Exists(stage)) Directory.Delete(stage, true);
        }
    }

    static string QuoteArgument(string value) {
        var result = new StringBuilder("\"");
        int slashes = 0;
        foreach (char c in value) {
            if (c == '\\') { slashes++; continue; }
            result.Append('\\', c == '"' ? 2 * slashes + 1 : slashes);
            result.Append(c);
            slashes = 0;
        }
        return result.Append('\\', 2 * slashes).Append('"').ToString();
    }

    [STAThread] static int Main(string[] args) {
        try {
            int data = Array.IndexOf(args, "--data");
            if (data >= 0 && data + 1 < args.Length)
                args[data + 1] = Path.GetFullPath(args[data + 1]);
            string runtime = Prepare();
            var launch = new ProcessStartInfo(Path.Combine(runtime, "Lanlet.Tray.exe"),
                string.Join(" ", args.Select(QuoteArgument))) {
                UseShellExecute = false,
                WorkingDirectory = runtime
            };
            using (var child = Process.Start(launch)) {
                // Explorer grants this explicitly launched bootstrap foreground
                // eligibility. Pass it only to our actual child, before exiting.
                // Windows remains free to decline when the user changed focus.
                if (!args.Contains("--autostart")) AllowSetForegroundWindow((uint)child.Id);
            }
            return 0;
        } catch (Exception error) {
            MessageBox.Show(error.Message, "Lanlet", MessageBoxButtons.OK, MessageBoxIcon.Error);
            return 1;
        }
    }
}
