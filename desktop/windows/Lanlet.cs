// Native Windows 10+ DNS-SD and a resident notification-area application.
using System;
using System.IO;
using System.IO.Pipes;
using System.Security.AccessControl;
using System.Management;
using Microsoft.Win32.SafeHandles;
using System.Linq;
using System.Net;
using System.Net.NetworkInformation;
using System.Net.Sockets;
using System.Diagnostics;
using System.Threading;
using System.Security.Cryptography;
using System.Security.Principal;
using System.Text;
using System.Text.RegularExpressions;
using System.Collections.Generic;
using System.Runtime.InteropServices;
using System.Windows.Forms;
using System.Drawing;
using System.Web.Script.Serialization;
using Microsoft.Win32;

static class Lanlet {
    static readonly JavaScriptSerializer Json = new JavaScriptSerializer();
    static Process server;
    static string managementUrl;
    static volatile string failure;
    static void Emit(object value) { lock(Json) { Console.WriteLine(Json.Serialize(value)); Console.Out.Flush(); } }
    [STAThread] static int Main(string[] args) {
        if(args.Length>0 && new[]{"--vault","--discovery","--self-test","--startup"}.Contains(args[0])) { Console.InputEncoding=new UTF8Encoding(false); Console.OutputEncoding=new UTF8Encoding(false); }
        if (args.Length > 1 && args[0] == "--open") { Process.Start(new ProcessStartInfo(args[1]){UseShellExecute=true}); return 0; }
        if (args.Length > 0 && args[0] == "--startup") return RunStartupCommand(args);
        if (args.Length > 0 && args[0] == "--vault") {
            string operation=args[1], directory=args[2], key=args[3];
            string name=BitConverter.ToString(SHA256.Create().ComputeHash(Encoding.UTF8.GetBytes(key))).Replace("-", "").ToLowerInvariant();
            string path=Path.Combine(directory, "credentials", name+".bin");
            try {
                if(operation=="get") { if(File.Exists(path)) Console.Write(Encoding.UTF8.GetString(ProtectedData.Unprotect(File.ReadAllBytes(path),null,DataProtectionScope.CurrentUser))); }
                else if(operation=="put") { Directory.CreateDirectory(Path.GetDirectoryName(path)); File.WriteAllBytes(path,ProtectedData.Protect(Encoding.UTF8.GetBytes(Console.In.ReadToEnd()),null,DataProtectionScope.CurrentUser)); }
                else if(operation=="delete" && File.Exists(path)) File.Delete(path);
                return 0;
            } catch(Exception e) { Console.Error.WriteLine(e.Message); return 1; }
        }
        if (args.Length > 0 && args[0] == "--discovery") return Discovery.Run(Int32.Parse(args[1]), args[2], args.Length>3?Int32.Parse(args[3]):0);
        if (args.Length > 0 && args[0] == "--self-test") {
            var test = new NotifyIcon(); test.Icon=Icon.ExtractAssociatedIcon(Application.ExecutablePath); test.Text="Lanlet test"; test.Visible=true;
            Application.DoEvents(); test.Dispose();
            Console.WriteLine("Windows NotifyIcon initialized and disposed"); return 0;
        }
        Application.EnableVisualStyles();
        try { return StartTray(args); }
        catch(Exception error) { MessageBox.Show(error.Message, "Lanlet", MessageBoxButtons.OK, MessageBoxIcon.Error); return 1; }
    }
    sealed class Activation {
        public string kind;
        public string assetsPath;
        internal string Key { get { return kind + "|" + (assetsPath ?? "").ToUpperInvariant(); } }
    }
    static readonly object ActivationLock = new object();
    static readonly Queue<Activation> Activations = new Queue<Activation>();
    static readonly Dictionary<string,DateTime> RecentActivations = new Dictionary<string,DateTime>();
    static volatile bool stopping;
    static string activeActivation;
    static bool openedHome;
    static NamedPipeServerStream listener;
    static string Serialize(object value) { lock(Json) return Json.Serialize(value); }
    static T Deserialize<T>(string value) { lock(Json) return Json.Deserialize<T>(value); }
    static void QueueActivation(Activation request) {
        lock(ActivationLock) {
            DateTime last;
            if(RecentActivations.TryGetValue(request.Key,out last) && (DateTime.UtcNow-last).TotalSeconds<2) return;
            if(activeActivation==request.Key || Activations.Any(item=>item.Key==request.Key)) return;
            if(Activations.Count>=32) throw new IOException("Too many pending Lanlet requests.");
            RecentActivations[request.Key]=DateTime.UtcNow;
            Activations.Enqueue(request);
        }
    }
    static Activation ParseActivation(string json) {
        var fields=Deserialize<Dictionary<string,object>>(json);
        if(fields==null || !fields.ContainsKey("kind") || fields.Keys.Any(key=>key!="kind" && key!="assetsPath")) throw new InvalidDataException("Invalid activation.");
        var kind=fields["kind"] as string;
        object asset; fields.TryGetValue("assetsPath",out asset);
        if(kind=="home" && asset==null) return new Activation{kind="home"};
        var path=asset as string;
        if(kind!="edition" || String.IsNullOrWhiteSpace(path) || path.Length>4096 || !Regex.IsMatch(path,@"^[A-Za-z]:[\\/]") || path.StartsWith(@"\\") || path.IndexOfAny(new[]{'\r','\n','\0'})>=0) throw new InvalidDataException("Invalid edition activation.");
        return new Activation{kind="edition",assetsPath=Path.GetFullPath(path)};
    }
    static string NamedId(string value) {
        using(var hash = SHA256.Create()) return BitConverter.ToString(hash.ComputeHash(Encoding.UTF8.GetBytes(value))).Replace("-", "");
    }
    // Resolve junction aliases before choosing a profile owner. No port, folder,
    // edition or executable version participates in this identity.
    [DllImport("kernel32.dll",CharSet=CharSet.Unicode,SetLastError=true)]
    static extern SafeFileHandle CreateFile(string path,uint access,uint share,IntPtr security,uint creation,uint flags,IntPtr template);
    [DllImport("kernel32.dll",CharSet=CharSet.Unicode,SetLastError=true)]
    static extern uint GetFinalPathNameByHandle(SafeFileHandle handle,StringBuilder path,uint length,uint flags);
    static string CanonicalDirectory(string path) {
        path=Path.GetFullPath(path);
        using(var handle=CreateFile(path,0,7,IntPtr.Zero,3,0x02000000,IntPtr.Zero)) {
            if(handle.IsInvalid) throw new IOException("Cannot resolve Lanlet profile directory.");
            var result=new StringBuilder(32768);
            uint length=GetFinalPathNameByHandle(handle,result,(uint)result.Capacity,0);
            if(length==0 || length>=result.Capacity) throw new IOException("Cannot resolve Lanlet profile directory.");
            path=result.ToString();
            if(path.StartsWith(@"\\?\UNC\",StringComparison.OrdinalIgnoreCase)) path=@"\\"+path.Substring(8);
            else if(path.StartsWith(@"\\?\")) path=path.Substring(4);
            return path.TrimEnd('\\');
        }
    }
    static bool Acquire(Mutex mutex,int timeout) {
        try { return mutex.WaitOne(timeout); } catch(AbandonedMutexException) { return true; }
    }
    static int StartTray(string[] args) {
        var dir=AppDomain.CurrentDomain.BaseDirectory;
        var data=Path.GetFullPath(Option(args,"--data",Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),"Lanlet")));
        Directory.CreateDirectory(data); data=CanonicalDirectory(data);
        int managerPort=Int32.Parse(Option(args,"--port","19431")),catalogPort=Int32.Parse(Option(args,"--catalog-port","19430"));
        var sid=WindowsIdentity.GetCurrent().User;
        var profile=NamedId(sid.Value+"|"+data.ToUpperInvariant());
        var pipe="Lanlet.Activate.v1."+profile;
        bool atSignIn=args.Contains("--autostart");
        var request=new Activation{kind="edition",assetsPath=Path.Combine(dir,"desktop")};
        var security=new MutexSecurity(); security.SetAccessRuleProtection(true,false);
        security.AddAccessRule(new MutexAccessRule(sid,MutexRights.FullControl,AccessControlType.Allow));
        bool created;
        // The global mutex also excludes another session for this Windows user.
        using(var owner=new Mutex(false,@"Global\Lanlet.Tray.v2."+profile,out created,security)) {
            while(!Acquire(owner,0)) {
                if(atSignIn) return 0;
                var watch=Stopwatch.StartNew();
                while(watch.ElapsedMilliseconds<15000) {
                    if(TryForward(pipe,request)) return 0;
                    if(Acquire(owner,100)) { owner.ReleaseMutex(); break; }
                }
                if(watch.ElapsedMilliseconds>=15000 && MessageBox.Show("邻站正在启动或退出，暂时无法接收打开请求。请稍候重试。\n\nLanlet is starting or stopping. Retry when it is ready.","Lanlet",MessageBoxButtons.RetryCancel,MessageBoxIcon.Information)!=DialogResult.Retry) return 1;
            }
            try {
                // Keep the previous mutex too, so 0.4.5 cannot start alongside us.
                using(var compatibility=new Mutex(false,@"Local\Lanlet.Tray."+profile)) {
                    while(!Acquire(compatibility,0)) {
                        if(atSignIn) return 0;
                        if(TryLegacyActivation(data,request)) return 0;
                        if(!OfferLegacyHandoff(data)) return 1;
                    }
                    try {
                        while(FindLegacyOwner(data)!=null) {
                            if(atSignIn) return 0;
                            if(TryLegacyActivation(data,request)) return 0;
                            if(!OfferLegacyHandoff(data)) return 1;
                        }
                        if(!atSignIn) QueueActivation(request);
                        var ipc=new Thread(()=>Listen(pipe,sid)){IsBackground=true}; ipc.Start();
                        try { return RunTray(dir,data,managerPort,catalogPort,atSignIn); }
                        finally { stopping=true; lock(ActivationLock) { if(listener!=null) listener.Dispose(); } ipc.Join(3000); }
                    } finally { compatibility.ReleaseMutex(); }
                }
            } finally { owner.ReleaseMutex(); }
        }
    }
    // The pipe grants only the owning SID access. Payloads are bounded typed
    // requests; they can never supply an executable, token, URL or shell command.
    static void Listen(string name,SecurityIdentifier sid) {
        var security=new PipeSecurity(); security.SetAccessRuleProtection(true,false);
        security.AddAccessRule(new PipeAccessRule(new SecurityIdentifier(WellKnownSidType.NetworkSid,null),PipeAccessRights.FullControl,AccessControlType.Deny));
        security.AddAccessRule(new PipeAccessRule(sid,PipeAccessRights.FullControl,AccessControlType.Allow));
        while(!stopping) {
            try {
                using(var pipe=new NamedPipeServerStream(name,PipeDirection.InOut,1,PipeTransmissionMode.Byte,PipeOptions.Asynchronous,4096,4096,security)) {
                    lock(ActivationLock) { if(stopping) return; listener=pipe; }
                    pipe.WaitForConnection();
                    string result;
                    try {
                        var request=ParseActivation(ReadFrame(pipe));
                        if(stopping) result="stopping";
                        else { QueueActivation(request); result="accepted"; }
                    } catch { result="invalid"; }
                    WriteFrame(pipe,result);
                }
            } catch(IOException) { } catch(ObjectDisposedException) { } catch(UnauthorizedAccessException) { return; }
            finally { lock(ActivationLock) listener=null; }
        }
    }
    static void ReadExact(Stream stream,byte[] buffer,int offset,int count) {
        while(count>0) {
            var pending=stream.BeginRead(buffer,offset,count,null,null);
            using(var signal=pending.AsyncWaitHandle) {
                if(!signal.WaitOne(3000)) { stream.Dispose(); throw new IOException("Activation timed out."); }
                int length=stream.EndRead(pending);
                if(length==0) throw new EndOfStreamException();
                offset+=length; count-=length;
            }
        }
    }
    static string ReadFrame(Stream stream) {
        var prefix=new byte[4]; ReadExact(stream,prefix,0,4); int length=BitConverter.ToInt32(prefix,0);
        if(length<1 || length>16384) throw new InvalidDataException("Activation too large.");
        var body=new byte[length]; ReadExact(stream,body,0,length);
        return new UTF8Encoding(false,true).GetString(body);
    }
    static void WriteFrame(Stream stream,string text) {
        var body=Encoding.UTF8.GetBytes(text); var prefix=BitConverter.GetBytes(body.Length);
        stream.Write(prefix,0,prefix.Length); stream.Write(body,0,body.Length); stream.Flush();
    }
    [DllImport("kernel32.dll",SetLastError=true)] static extern bool GetNamedPipeServerProcessId(SafePipeHandle pipe,out uint processId);
    [DllImport("kernel32.dll",SetLastError=true)] static extern IntPtr OpenProcess(uint access,bool inherit,uint processId);
    [DllImport("advapi32.dll",SetLastError=true)] static extern bool OpenProcessToken(IntPtr process,uint access,out IntPtr token);
    [DllImport("kernel32.dll")] static extern bool CloseHandle(IntPtr handle);
    [DllImport("user32.dll",SetLastError=true)] static extern bool AllowSetForegroundWindow(uint processId);
    static bool SameUserPipeServer(NamedPipeClientStream pipe,out uint id) {
        if(!GetNamedPipeServerProcessId(pipe.SafePipeHandle,out id)) return false;
        var process=OpenProcess(0x1000,false,id);if(process==IntPtr.Zero) return false;
        try {
            IntPtr token;if(!OpenProcessToken(process,8,out token)) return false;
            try { using(var identity=new WindowsIdentity(token)) return identity.User==WindowsIdentity.GetCurrent().User; }
            finally { CloseHandle(token); }
        } finally { CloseHandle(process); }
    }
    static bool TryForward(string name,Activation request) {
        try {
            using(var pipe=new NamedPipeClientStream(".",name,PipeDirection.InOut,PipeOptions.Asynchronous,TokenImpersonationLevel.Identification)) {
                pipe.Connect(250);
                uint ownerId;
                if(!SameUserPipeServer(pipe,out ownerId)) return false;
                // This path is reached only for an explicit launch, never sign-in.
                // Transfer the caller's eligibility to the verified owning tray
                // before it receives the activation, without forcing any window.
                AllowSetForegroundWindow(ownerId);
                WriteFrame(pipe,Serialize(request));
                return ReadFrame(pipe)=="accepted";
            }
        } catch(IOException) { return false; } catch(TimeoutException) { return false; }
    }
    [DllImport("shell32.dll",CharSet=CharSet.Unicode)] static extern IntPtr CommandLineToArgvW(string command,out int count);
    [DllImport("kernel32.dll")] static extern IntPtr LocalFree(IntPtr memory);
    static string[] Arguments(string command) {
        int count; var pointer=CommandLineToArgvW(command,out count);
        if(pointer==IntPtr.Zero) return new string[0];
        try { var result=new string[count]; for(int i=0;i<count;i++) result[i]=Marshal.PtrToStringUni(Marshal.ReadIntPtr(pointer,i*IntPtr.Size)); return result; }
        finally { LocalFree(pointer); }
    }
    static bool SameProfile(string[] arguments,string data) {
        var candidate=Option(arguments,"--data",null);
        if(candidate==null || !Path.IsPathRooted(candidate) || !Directory.Exists(candidate)) return false;
        return String.Equals(CanonicalDirectory(candidate),data,StringComparison.OrdinalIgnoreCase);
    }
    sealed class LegacyOwner {
        internal string Folder,Data;
        internal int TrayId,CoreId;
        internal DateTime Started;
        public override string ToString() { return Folder+"\n"+(TrayId==0 ? "Core PID "+CoreId : "Tray PID "+TrayId); }
    }
    static LegacyOwner FindLegacyOwner(string data) {
        // A listening port is not an identity. Match a same-user Lanlet tray/core
        // pair, its installed paths and its explicit canonical profile instead.
        using(var query=new ManagementObjectSearcher("SELECT * FROM Win32_Process WHERE Name='lanlet.exe'"))
        using(var rows=query.Get()) foreach(ManagementObject row in rows) {
            using(row) {
                var executable=row["ExecutablePath"] as string; var command=row["CommandLine"] as string;
                if(String.IsNullOrEmpty(executable) || String.IsNullOrEmpty(command)) continue;
                var arguments=Arguments(command);
                if(!arguments.Contains("desktop") || !SameProfile(arguments,data)) continue;
                using(var owner=row.InvokeMethod("GetOwnerSid",null,null)) {
                    if(owner==null || (string)owner["Sid"]!=WindowsIdentity.GetCurrent().User.Value) continue;
                }
                string folder=Path.GetDirectoryName(executable);
                var assets=Option(arguments,"--assets",null);
                if(!File.Exists(Path.Combine(folder,"Lanlet.Tray.exe")) || assets==null || !Directory.Exists(assets) ||
                   !String.Equals(CanonicalDirectory(assets),CanonicalDirectory(Path.Combine(folder,"desktop")),StringComparison.OrdinalIgnoreCase)) continue;
                LegacyOwner candidate;
                try {
                    using(var process=Process.GetProcessById(Convert.ToInt32(row["ProcessId"])))
                        candidate=new LegacyOwner{Folder=folder,Data=Option(arguments,"--data",null),CoreId=process.Id,Started=process.StartTime};
                } catch(ArgumentException) { continue; } catch(InvalidOperationException) { continue; }
                using(var parent=new ManagementObject("Win32_Process.Handle='"+row["ParentProcessId"]+"'")) {
                    try {
                        parent.Get();
                        if(String.Equals(parent["ExecutablePath"] as string,Path.Combine(folder,"Lanlet.Tray.exe"),StringComparison.OrdinalIgnoreCase))
                            candidate.TrayId=Convert.ToInt32(parent["ProcessId"]);
                    } catch(ManagementException) { }
                    catch(ArgumentException) { }
                    catch(InvalidOperationException) { }
                    catch(System.ComponentModel.Win32Exception) { }
                }
                // Old trays can disappear before their child. Keep the profile
                // occupied until that positively identified core also exits.
                return candidate;
            }
        }
        return null;
    }
    [DllImport("iphlpapi.dll",SetLastError=true)]
    static extern uint GetExtendedTcpTable(IntPtr table,ref int size,bool ordered,int family,int tableClass,uint reserved);
    static bool OwnsListener(int port,int processId) {
        int size=0; GetExtendedTcpTable(IntPtr.Zero,ref size,false,2,3,0);
        if(size<4 || size>16*1024*1024) return false;
        var table=Marshal.AllocHGlobal(size);
        try {
            if(GetExtendedTcpTable(table,ref size,false,2,3,0)!=0) return false;
            int count=Marshal.ReadInt32(table);
            if(count<0 || count>(size-4)/24) return false;
            for(int i=0;i<count;i++) {
                int start=4+i*24;
                var bytes=BitConverter.GetBytes(Marshal.ReadInt32(table,start+8));
                uint address=unchecked((uint)Marshal.ReadInt32(table,start+4));
                if(Marshal.ReadInt32(table,start)==2 && bytes[0]*256+bytes[1]==port &&
                   (address==0 || address==0x0100007f) && Marshal.ReadInt32(table,start+20)==processId) return true;
            }
            return false;
        } finally { Marshal.FreeHGlobal(table); }
    }
    static string FileDigest(string path) {
        using(var stream=File.OpenRead(path)) using(var sha=SHA256.Create()) return BitConverter.ToString(sha.ComputeHash(stream)).Replace("-","").ToLowerInvariant();
    }
    static bool RegularPath(string path) {
        for(var item=new FileInfo(Path.GetFullPath(path)) as FileSystemInfo;item!=null;) {
            if((item.Attributes&FileAttributes.ReparsePoint)!=0) return false;
            var file=item as FileInfo; item=file!=null ? file.Directory : ((DirectoryInfo)item).Parent;
        }
        return true;
    }
    static bool LegacyCanOpen(LegacyOwner owner,string data,Activation request,out string homeEvent,out int port) {
        homeEvent=null;port=0;
        if(owner.TrayId==0) return false;
        var manifest=Path.Combine(request.assetsPath,"packs","preloads.json");
        if(!File.Exists(manifest) || !RegularPath(manifest) || new FileInfo(manifest).Length>1024*1024) return false;
        var config=Deserialize<Dictionary<string,object>>(File.ReadAllText(manifest));
        object schema,first,declared;
        if(config==null || !config.TryGetValue("schema",out schema) || !(schema is int) || (int)schema!=1 || !config.TryGetValue("packs",out declared)) return false;
        config.TryGetValue("firstLaunch",out first);
        var id=first as string;
        if(first!=null && (id==null || !Regex.IsMatch(id,@"^[a-z0-9]+(?:[.-][a-z0-9]+)*$"))) return false;
        var entries=declared as System.Collections.IList;
        if(entries==null || entries.Count>256) return false;
        var installed=Path.Combine(data,"installed.json");
        if(!File.Exists(installed) || new FileInfo(installed).Length>4*1024*1024) return false;
        var index=Deserialize<Dictionary<string,object>>(File.ReadAllText(installed));
        if(index==null) return false;
        var seen=new Dictionary<string,object>();
        object pending=null;
        var ledger=Path.Combine(data,"desktop-preloads-v1.json");
        if(File.Exists(ledger)) {
            if(new FileInfo(ledger).Length>4*1024*1024) return false;
            var state=Deserialize<Dictionary<string,object>>(File.ReadAllText(ledger));
            object recorded;
            if(state==null || !state.TryGetValue("schema",out schema) || !(schema is int) || (int)schema!=1 ||
               !state.TryGetValue("seen",out recorded) || !(recorded is Dictionary<string,object>)) return false;
            seen=(Dictionary<string,object>)recorded;
            state.TryGetValue("pendingLaunch",out pending);
        }
        var ids=new HashSet<string>(StringComparer.Ordinal);
        var files=new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        Dictionary<string,object> selected=null;
        // Old owners cannot reconcile a composition. Only reuse one after all
        // incoming archives are verified and every declared app is already an
        // exact installed match, or was intentionally removed (except target).
        // Stored archives need no reread: installed metadata came from the old
        // manager's validated imports; we are not installing anything here.
        foreach(var value in entries) {
            var entry=value as Dictionary<string,object>;
            object rawId,rawVersion,rawDigest,rawAsset;
            if(entry==null || !entry.TryGetValue("id",out rawId) || !entry.TryGetValue("version",out rawVersion) ||
               !entry.TryGetValue("digest",out rawDigest) || !entry.TryGetValue("asset",out rawAsset)) return false;
            var packId=rawId as string;var version=rawVersion as string;var digest=rawDigest as string;var asset=rawAsset as string;
            if(packId==null || !Regex.IsMatch(packId,@"^[a-z0-9]+(?:[.-][a-z0-9]+)*$") || !ids.Add(packId) ||
               String.IsNullOrWhiteSpace(version) || version.Length>128 ||
               asset==null || !Regex.IsMatch(asset,@"^(?:assets/)?packs/[A-Za-z0-9][A-Za-z0-9._-]*\.zip$") ||
               !files.Add(Path.GetFileName(asset)) || digest==null || !Regex.IsMatch(digest,@"^[a-f0-9]{64}$")) return false;
            var archive=Path.Combine(Path.GetDirectoryName(manifest),Path.GetFileName(asset));
            if(!File.Exists(archive) || !RegularPath(archive) || new FileInfo(archive).Length>64*1024*1024 || FileDigest(archive)!=digest) return false;
            object record;
            if(!index.TryGetValue(packId,out record)) {
                object known;
                if(packId==id || !seen.TryGetValue(packId,out known) || !(known is bool) || !(bool)known) return false;
                continue;
            }
            var pack=record as Dictionary<string,object>;
            object actualId,actualVersion,actualDigest;
            if(pack==null || !pack.TryGetValue("id",out actualId) || !pack.TryGetValue("version",out actualVersion) ||
               !pack.TryGetValue("digest",out actualDigest) || (actualId as string)!=packId ||
               (actualVersion as string)!=version || (actualDigest as string)!=digest) return false;
            if(packId==id) selected=pack;
        }
        using(var process=Process.GetProcessById(owner.CoreId)) if(process.HasExited || process.StartTime!=owner.Started) return false;
        if(id==null) {
            // Its event cannot express "home" while an older manager still has
            // an automatic game launch pending; require a graceful switch then.
            if(pending!=null) return false;
            var profile=NamedId(WindowsIdentity.GetCurrent().User.Value+"|"+owner.Data.TrimEnd('\\').ToUpperInvariant());
            homeEvent=@"Local\Lanlet.Open."+profile+"."+NamedId((owner.Folder+Path.DirectorySeparatorChar).ToUpperInvariant());
            return true;
        }
        object rawPort;
        if(selected==null || !selected.TryGetValue("port",out rawPort) || !(rawPort is int)) return false;
        port=(int)rawPort;
        return port>=1024 && port<=65535 && OwnsListener(port,owner.CoreId);
    }
    static bool TryLegacyActivation(string data,Activation request) {
        try {
            var owner=FindLegacyOwner(data);if(owner==null) return false;
            string homeEvent;int port;
            if(!LegacyCanOpen(owner,data,request,out homeEvent,out port)) return false;
            if(homeEvent!=null) {
                EventWaitHandle active;
                if(!EventWaitHandle.TryOpenExisting(homeEvent,out active)) return false;
                using(active) {
                    AllowSetForegroundWindow((uint)owner.TrayId);
                    active.Set();
                }
                return true;
            }
            // Nothing supplied over IPC or HTTP becomes a URI here. The index
            // port must belong to the verified same-profile, same-user old core.
            // The global owner mutex serializes compatibility double-clicks.
            string stamp=Path.Combine(Path.GetTempPath(),"Lanlet.activation."+NamedId(data.ToUpperInvariant())+"."+owner.CoreId);
            if(File.Exists(stamp) && (DateTime.UtcNow-File.GetLastWriteTimeUtc(stamp)).TotalSeconds<2 && File.ReadAllText(stamp)==request.Key) return true;
            if(!OwnsListener(port,owner.CoreId)) return false;
            Process.Start(new ProcessStartInfo("http://127.0.0.1:"+port+"/"){UseShellExecute=true});
            File.WriteAllText(stamp,request.Key);return true;
        } catch(IOException) { return false; } catch(ArgumentException) { return false; } catch(KeyNotFoundException) { return false; } catch(InvalidOperationException) { return false; }
    }
    static bool OfferLegacyHandoff(string data) {
        var identity=FindLegacyOwner(data);
        string detail=identity==null ? "此资料仍由另一个邻站托盘实例持有。\nThis profile is still held by another Lanlet tray." : "已识别正在使用此资料的旧版邻站：\nIdentified the older Lanlet using this profile:\n"+identity;
        if(identity!=null && identity.TrayId==0)
            return MessageBox.Show(detail+"\n\n旧版托盘已经退出，但后台服务仍在运行。请等待保存完成；若该服务由终端启动，请从原终端正常停止，再点“重试”。\n\nThe older tray has exited, but its service is still running. Wait for it to finish saving, or stop it normally from its original terminal, then Retry.","Lanlet · 版本交接 / Switch edition",MessageBoxButtons.RetryCancel,MessageBoxIcon.Information)==DialogResult.Retry;
        return MessageBox.Show(detail+"\n\n请在该版本的托盘菜单选择 Quit Lanlet（退出邻站），再点“重试”；当前打开请求会继续。取消将保留现有程序。\n\nChoose Quit Lanlet in that version's tray, then Retry to continue this request. Cancel keeps it running.","Lanlet · 版本交接 / Switch edition",MessageBoxButtons.RetryCancel,MessageBoxIcon.Information)==DialogResult.Retry;
    }
    static int RunTray(string dir,string data,int managerPort,int catalogPort,bool atSignIn) {
        var launch=new ProcessStartInfo(Path.Combine(dir,"lanlet.exe"),"--data "+Quote(data)+" desktop --assets "+Quote(Path.Combine(dir,"desktop"))+" --port "+managerPort+" --catalog-port "+catalogPort);
        launch.StandardOutputEncoding=new UTF8Encoding(false);launch.StandardErrorEncoding=new UTF8Encoding(false);launch.UseShellExecute=false;launch.CreateNoWindow=true;launch.RedirectStandardOutput=true;launch.RedirectStandardError=true;
        server=new Process();server.StartInfo=launch;server.EnableRaisingEvents=true;
        server.ErrorDataReceived+=(s,e)=>{if(e.Data!=null) failure=e.Data;};
        server.Start();server.BeginErrorReadLine();
        string line;
        while((line=server.StandardOutput.ReadLine())!=null) {
            if(line.StartsWith("Lanlet Desktop ")) { managementUrl=line.Substring(15);break; }
        }
        if(managementUrl==null) {
            server.WaitForExit();server.Dispose();
            MessageBox.Show("邻站未能启动。端口可能被其他程序占用，或资料正由另一服务使用。\n\nLanlet could not start. A port may be occupied by another program, or another service may own this profile.\n\n"+failure,"Lanlet");return 1;
        }
        var tray=new NotifyIcon();tray.Icon=Icon.ExtractAssociatedIcon(Application.ExecutablePath);tray.Text="Lanlet · running";tray.Visible=true;
        var menu=new ContextMenuStrip();
        menu.Items.Add("Open Lanlet",null,(s,e)=>QueueActivation(new Activation{kind="home"}));
        menu.Items.Add("Start LAN sharing",null,(s,e)=>Control("start"));
        menu.Items.Add("Stop LAN sharing",null,(s,e)=>Control("stop"));
        var autostart=new ToolStripMenuItem("Start at sign in");menu.Items.Add(autostart);ConfigureAutostart(menu,autostart,data,managerPort,catalogPort,atSignIn);
        menu.Items.Add("Quit Lanlet",null,(s,e)=>{stopping=true;Application.Exit();});
        tray.ContextMenuStrip=menu;tray.DoubleClick+=(s,e)=>QueueActivation(new Activation{kind="home"});
        var timer=new System.Windows.Forms.Timer();timer.Interval=200;
        timer.Tick+=(s,e)=>{
            if(server.HasExited) { stopping=true;timer.Stop();if(server.ExitCode!=0) MessageBox.Show(failure??"Lanlet service exited.","Lanlet");Application.Exit();return; }
            Activation request=null;
            lock(ActivationLock) if(Activations.Count>0) { request=Activations.Dequeue();activeActivation=request.Key; }
            if(request!=null) {
                try { Activate(request); }
                finally { lock(ActivationLock) { RecentActivations[request.Key]=DateTime.UtcNow;activeActivation=null; } }
            }
        };
        try { timer.Start();Application.Run(); }
        finally {
            stopping=true;tray.Visible=false;tray.Dispose();timer.Dispose();menu.Dispose();
            if(!server.HasExited) {
                Control("quit");
                // Hold both profile mutexes until the child has actually exited.
                // A slow save must not let a replacement race the old core.
                server.WaitForExit();
            }
            server.Dispose();
        }
        return 0;
    }
    static void Activate(Activation request) {
        try {
            // owner is synthesized here, never read from the pipe. A cold owner
            // (including hidden autostart) first leaves a manager tab behind;
            // its ready page claims the one-shot game launch in the foreground.
            var body=new {kind=request.kind,assetsPath=request.assetsPath,owner=!openedHome};
            var response=Deserialize<Dictionary<string,object>>(Request("activate",body,120000));
            if((string)response["kind"]=="home") { Open();openedHome=true; }
            // Edition launch and history are owned by the manager; opening the
            // manager here would steal the foreground from the selected game.
        } catch(Exception error) {
            if(MessageBox.Show("无法打开此发行版。可以打开邻站查看功能包或重试。\n\nThis edition could not be opened. Open Lanlet to inspect your library or retry.\n\n"+error.Message,"Lanlet",MessageBoxButtons.OKCancel,MessageBoxIcon.Warning)==DialogResult.OK) Open();
        }
    }
    const string RunKey = @"Software\Microsoft\Windows\CurrentVersion\Run";
    const string StartupApprovedKey = @"Software\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved\Run";
    // Tests redirect both paths to a disposable HKCU subtree. Production never
    // accepts a registry root from the command line or authenticated web UI.
    static string StartupRunKeyPath = RunKey;
    static string StartupApprovedKeyPath = StartupApprovedKey;
    sealed class StartupRegistration {
        internal string executable,data;
        internal int managerPort,catalogPort;
        internal string Command(string currentExecutable) {
            return Quote(currentExecutable)+" --data "+Quote(data)+" --port "+managerPort+" --catalog-port "+catalogPort+" --autostart";
        }
    }
    sealed class StartupState {
        internal bool enabled,available,registered;
        internal StartupState(bool enabledValue,bool availableValue,bool registeredValue) { enabled=enabledValue;available=availableValue;registered=registeredValue; }
    }
    static string ProfilePath(string data) {
        if(String.IsNullOrWhiteSpace(data) || !Path.IsPathRooted(data)) throw new ArgumentException("The Lanlet data directory must be an absolute path.");
        string normalized=Path.GetFullPath(data);
        string root=Path.GetPathRoot(normalized);
        if(!String.Equals(normalized,root,StringComparison.OrdinalIgnoreCase)) normalized=normalized.TrimEnd(Path.DirectorySeparatorChar,Path.AltDirectorySeparatorChar);
        if(String.IsNullOrEmpty(normalized)) throw new ArgumentException("The Lanlet data directory is invalid.");
        return normalized;
    }
    // Ownership requires the complete command shape emitted by Lanlet, not just
    // the value name or an executable basename. The optional flag covers entries
    // written by older releases.
    static StartupRegistration ParseStartupCommand(object value) {
        string command=value as string;
        if(String.IsNullOrWhiteSpace(command) || command.IndexOfAny(new[]{'\r','\n','\0'})>=0) return null;
        string[] args=Arguments(command);
        if(args==null || (args.Length!=7 && args.Length!=8) ||
           args[1]!="--data" || args[3]!="--port" || args[5]!="--catalog-port" ||
           (args.Length==8 && args[7]!="--autostart")) return null;
        int manager,catalog;
        if(!Int32.TryParse(args[4],out manager) || manager<0 || manager>65535 ||
           !Int32.TryParse(args[6],out catalog) || catalog<0 || catalog>65535) return null;
        string emitted=Quote(args[0])+" --data "+Quote(args[2])+" --port "+manager+" --catalog-port "+catalog+(args.Length==8 ? " --autostart" : "");
        if(!String.Equals(command,emitted,StringComparison.Ordinal)) return null;
        try {
            string executable=Path.GetFullPath(args[0]);
            if(!Path.IsPathRooted(args[0]) || !String.Equals(Path.GetFileName(executable),"Lanlet.Tray.exe",StringComparison.OrdinalIgnoreCase)) return null;
            return new StartupRegistration{executable=executable,data=ProfilePath(args[2]),managerPort=manager,catalogPort=catalog};
        } catch(ArgumentException) { return null; } catch(NotSupportedException) { return null; } catch(PathTooLongException) { return null; }
    }
    static bool SameProfile(StartupRegistration registration,string data) {
        return registration!=null && String.Equals(registration.data,ProfilePath(data),StringComparison.OrdinalIgnoreCase);
    }
    static object ReadRegistryValue(RegistryKey key,string name) {
        return key==null ? null : key.GetValue(name,null,RegistryValueOptions.DoNotExpandEnvironmentNames);
    }
    static object StartupApprovalValue() {
        using(var key=Registry.CurrentUser.OpenSubKey(StartupApprovedKeyPath)) {
            return ReadRegistryValue(key,"Lanlet");
        }
    }
    static bool StartupIsOsDisabled() {
        var bytes=StartupApprovalValue() as byte[];
        // Windows currently uses even states for enabled and odd states for
        // disabled Run entries (normally 02 and 03; 06/07 also occur).
        return bytes!=null && bytes.Length>0 && (bytes[0]&1)==1;
    }
    static StartupState GetStartupState(string data) {
        object value;
        using(var key=Registry.CurrentUser.OpenSubKey(StartupRunKeyPath)) value=ReadRegistryValue(key,"Lanlet");
        // Windows can leave StartupApproved metadata after its Run value was
        // deleted. Expose that residue so Settings can offer a cleanup retry;
        // DisableStartup still re-reads Run and will not touch a new owner.
        if(value==null) return new StartupState(false,true,StartupApprovalValue()!=null);
        var registration=ParseStartupCommand(value);
        if(!SameProfile(registration,data)) return new StartupState(false,false,false);
        return new StartupState(!StartupIsOsDisabled(),true,true);
    }
    static void EnableStartup(string data,int managerPort,int catalogPort,string executable) {
        data=ProfilePath(data);executable=Path.GetFullPath(executable);
        if(managerPort<1 || managerPort>65535 || catalogPort<1 || catalogPort>65535) throw new ArgumentOutOfRangeException("port","Startup ports must be between 1 and 65535.");
        if(!String.Equals(Path.GetFileName(executable),"Lanlet.Tray.exe",StringComparison.OrdinalIgnoreCase) || !File.Exists(executable))
            throw new FileNotFoundException("The trusted Lanlet.Tray.exe could not be found.",executable);
        using(var key=Registry.CurrentUser.CreateSubKey(StartupRunKeyPath)) {
            var existing=ReadRegistryValue(key,"Lanlet");
            if(existing!=null && !SameProfile(ParseStartupCommand(existing),data))
                throw new InvalidOperationException("The current user's Lanlet startup name is owned by another command or data profile. Disable that entry in Windows Startup Apps first.");
            key.SetValue("Lanlet",new StartupRegistration{data=data,managerPort=managerPort,catalogPort=catalogPort}.Command(executable),RegistryValueKind.String);
        }
        using(var approved=Registry.CurrentUser.OpenSubKey(StartupApprovedKeyPath,true)) if(approved!=null) approved.DeleteValue("Lanlet",false);
    }
    static void DisableStartup(string data) {
        data=ProfilePath(data);bool mayClearApproval=false;
        using(var key=Registry.CurrentUser.OpenSubKey(StartupRunKeyPath,true)) {
            var existing=ReadRegistryValue(key,"Lanlet");
            if(existing==null) mayClearApproval=true;
            else if(SameProfile(ParseStartupCommand(existing),data)) { key.DeleteValue("Lanlet",false);mayClearApproval=true; }
        }
        // Never alter StartupApproved metadata that currently belongs to a
        // foreign Run value. With no Run value, a Lanlet residue is ours.
        if(mayClearApproval) using(var approved=Registry.CurrentUser.OpenSubKey(StartupApprovedKeyPath,true)) if(approved!=null) approved.DeleteValue("Lanlet",false);
    }
    static void MigrateStartup(string data,string executable) {
        data=ProfilePath(data);executable=Path.GetFullPath(executable);
        using(var key=Registry.CurrentUser.OpenSubKey(StartupRunKeyPath,true)) {
            var existing=ReadRegistryValue(key,"Lanlet");
            var registration=ParseStartupCommand(existing);
            if(!SameProfile(registration,data) || StartupIsOsDisabled()) return;
            // Preserve the ports selected when the user opted in. A normal
            // launch of the upgraded tray is the only implicit migration.
            string updated=registration.Command(executable);
            if(!String.Equals(existing as string,updated,StringComparison.Ordinal)) key.SetValue("Lanlet",updated,RegistryValueKind.String);
        }
    }
    static string TrustedTrayExecutable() {
        string helper=Path.GetFullPath(Application.ExecutablePath);
        if(!String.Equals(Path.GetFileName(helper),"Lanlet.Native.exe",StringComparison.OrdinalIgnoreCase))
            throw new InvalidOperationException("The startup command must be run by Lanlet.Native.exe.");
        var desktop=Directory.GetParent(Path.GetDirectoryName(helper));
        if(desktop==null) throw new InvalidOperationException("Lanlet's installed layout is incomplete.");
        return Path.Combine(desktop.FullName,"Lanlet.Tray.exe");
    }
    static int RequiredPort(string value,string option) {
        int port;if(!Int32.TryParse(value,out port) || port<1 || port>65535) throw new ArgumentException(option+" must be between 1 and 65535.");return port;
    }
    static int RunStartupCommand(string[] args) {
        try {
            if(args.Length!=8 || !new[]{"status","enable","disable"}.Contains(args[1]))
                throw new ArgumentException("Usage: Lanlet.Native.exe --startup <status|enable|disable> --data DIR --port N --catalog-port N");
            var options=new Dictionary<string,string>(StringComparer.Ordinal);
            for(int i=2;i<args.Length;i+=2) {
                if(i+1>=args.Length || !new[]{"--data","--port","--catalog-port"}.Contains(args[i]) || options.ContainsKey(args[i]))
                    throw new ArgumentException("Startup options must contain --data, --port, and --catalog-port exactly once.");
                options[args[i]]=args[i+1];
            }
            if(options.Count!=3 || !options.ContainsKey("--data") || !options.ContainsKey("--port") || !options.ContainsKey("--catalog-port"))
                throw new ArgumentException("Startup options must contain --data, --port, and --catalog-port exactly once.");
            string data=ProfilePath(options["--data"]);int manager=RequiredPort(options["--port"],"--port"),catalog=RequiredPort(options["--catalog-port"],"--catalog-port");
            if(args[1]=="enable") EnableStartup(data,manager,catalog,TrustedTrayExecutable());
            else if(args[1]=="disable") DisableStartup(data);
            var state=GetStartupState(data);Emit(new {enabled=state.enabled,available=state.available,registered=state.registered});return 0;
        } catch(Exception error) {
            Console.Error.WriteLine("Lanlet startup command failed: "+error.Message);return 1;
        }
    }
    static void RefreshStartupMenu(ToolStripMenuItem item,string data) {
        try { var state=GetStartupState(data);item.Checked=state.enabled;item.Enabled=state.available;item.ToolTipText=state.available ? "" : "Another command or Lanlet data profile owns this startup entry."; }
        catch(Exception error) { item.Checked=false;item.Enabled=false;item.ToolTipText=error.Message; }
    }
    static void ConfigureAutostart(ContextMenuStrip menu,ToolStripMenuItem item,string data,int managerPort,int catalogPort,bool atSignIn) {
        string exe=Application.ExecutablePath;
        if(!atSignIn) try { MigrateStartup(data,exe); } catch { /* Refresh reports registry availability without interrupting launch. */ }
        RefreshStartupMenu(item,data);
        menu.Opening+=(s,e)=>RefreshStartupMenu(item,data);
        item.Click+=(s,e)=>{
            try {
                var state=GetStartupState(data);
                if(!state.available) throw new InvalidOperationException("Another command or Lanlet data profile owns this startup entry.");
                if(state.enabled) DisableStartup(data); else EnableStartup(data,managerPort,catalogPort,exe);
                RefreshStartupMenu(item,data);
            } catch(Exception error) { RefreshStartupMenu(item,data);MessageBox.Show(error.Message,"Lanlet"); }
        };
    }
    static string Option(string[] args,string key,string fallback) { int i=Array.IndexOf(args,key);return i>=0 && i+1<args.Length?args[i+1]:fallback; }
    static string Quote(string value) {
        var text=new StringBuilder("\"");int slashes=0;
        foreach(char c in value) {
            if(c=='\\'){slashes++;continue;}
            if(c=='"'){text.Append('\\',slashes*2+1);text.Append(c);}
            else {text.Append('\\',slashes);text.Append(c);}
            slashes=0;
        }
        text.Append('\\',slashes*2);text.Append('"');return text.ToString();
    }
    static void Open() { Process.Start(new ProcessStartInfo(managementUrl){UseShellExecute=true}); }
    static string Request(string action,object body,int timeout) {
        var uri=new Uri(managementUrl);
        var request=(HttpWebRequest)WebRequest.Create(uri.GetLeftPart(UriPartial.Authority)+"/api/"+action);
        request.Proxy=null;request.AllowAutoRedirect=false;request.Method="POST";request.ContentType="application/json";
        request.Headers["Origin"]=uri.GetLeftPart(UriPartial.Authority);request.Headers["Authorization"]="Bearer "+uri.Fragment.Substring(1);request.Timeout=timeout;
        using(var writer=new StreamWriter(request.GetRequestStream())) writer.Write(Serialize(body));
        using(var response=request.GetResponse()) using(var reader=new StreamReader(response.GetResponseStream())) return reader.ReadToEnd();
    }
    static void Control(string action) {
        try { Request(action,new {},5000); }
        catch(Exception error) { MessageBox.Show(error.Message,"Lanlet"); }
    }
    static class Discovery {
        [UnmanagedFunctionPointer(CallingConvention.Winapi)] delegate void Callback(uint status,IntPtr context,IntPtr result);
        [StructLayout(LayoutKind.Sequential)] struct Query { public uint version, index; public IntPtr name; public Callback callback; public IntPtr context; }
        [StructLayout(LayoutKind.Sequential)] struct Registration { public uint version,index; public IntPtr instance; public Callback callback; public IntPtr context, credentials; [MarshalAs(UnmanagedType.Bool)] public bool unicast; }
        [StructLayout(LayoutKind.Sequential)] struct Instance { public IntPtr name,host,ipv4,ipv6; public ushort port,priority,weight; public uint count; public IntPtr keys,values; public uint index; }
        [StructLayout(LayoutKind.Sequential)] struct Record { public IntPtr next,name; public ushort type,length; public uint flags,ttl,reserved; public IntPtr data; }
        [DllImport("dnsapi.dll",CharSet=CharSet.Unicode)] static extern IntPtr DnsServiceConstructInstance(string name,string host,IntPtr ipv4,IntPtr ipv6,ushort port,ushort priority,ushort weight,uint count,[MarshalAs(UnmanagedType.LPArray,ArraySubType=UnmanagedType.LPWStr)]string[] keys,[MarshalAs(UnmanagedType.LPArray,ArraySubType=UnmanagedType.LPWStr)]string[] values);
        [DllImport("dnsapi.dll")] static extern uint DnsServiceRegister(ref Registration request,IntPtr cancel);
        [DllImport("dnsapi.dll")] static extern uint DnsServiceDeRegister(ref Registration request,IntPtr cancel);
        [DllImport("dnsapi.dll")] static extern uint DnsServiceBrowse(ref Query request,IntPtr cancel);
        [DllImport("dnsapi.dll")] static extern uint DnsServiceBrowseCancel(IntPtr cancel);
        [DllImport("dnsapi.dll")] static extern uint DnsServiceResolve(ref Query request,IntPtr cancel);
        [DllImport("dnsapi.dll")] static extern void DnsServiceFreeInstance(IntPtr instance);
        [DllImport("dnsapi.dll")] static extern void DnsRecordListFree(IntPtr records,int freeType);
        static Callback browseCallback=Browse, resolveCallback=Resolved, registerCallback=Registered;
        static Dictionary<string,DateTime> resolving=new Dictionary<string,DateTime>();
        sealed class Pending { internal IntPtr name,cancel; internal GCHandle handle; internal void Free(){Marshal.FreeHGlobal(name);Marshal.FreeHGlobal(cancel);handle.Free();} }
        static void Registered(uint status,IntPtr context,IntPtr result) {
            if(status!=0) Emit(new{ @event="error",message="DNS-SD registration: "+status});
            else Emit(new{@event="registered"});
            if(result!=IntPtr.Zero) DnsServiceFreeInstance(result);
        }
        static void Browse(uint status,IntPtr context,IntPtr records) {
            try {
                if(status!=0) { if(status!=1223) Emit(new{@event="error",message="DNS-SD browse: "+status}); return; }
                for(var ptr=records;ptr!=IntPtr.Zero;) {
                    var record=(Record)Marshal.PtrToStructure(ptr,typeof(Record)); ptr=record.next;
                    if(record.type!=12 || record.data==IntPtr.Zero)continue;
                    string name=Marshal.PtrToStringUni(record.data);
                    if(record.ttl==0) {Emit(new{@event="lost",name=name});continue;}
                    lock(resolving) {
                        DateTime previous;
                        if(resolving.TryGetValue(name,out previous) && (DateTime.UtcNow-previous).TotalSeconds<10) continue;
                        resolving[name]=DateTime.UtcNow;
                    }
                    IntPtr queryName=Marshal.StringToHGlobalUni(name);
                    var pending=new Pending{name=queryName,cancel=Marshal.AllocHGlobal(IntPtr.Size)};
                    Marshal.WriteIntPtr(pending.cancel,IntPtr.Zero);pending.handle=GCHandle.Alloc(pending);
                    var query=new Query{version=1,index=(uint)context.ToInt64(),name=queryName,callback=resolveCallback,context=GCHandle.ToIntPtr(pending.handle)};
                    uint result=DnsServiceResolve(ref query,pending.cancel);
                    if(result!=9506 && result!=0) { pending.Free(); Emit(new{@event="error",message="DNS-SD resolve: "+result}); }
                }
            } catch(Exception e){Emit(new{@event="error",message=e.Message});}
            finally {if(records!=IntPtr.Zero)DnsRecordListFree(records,1);}
        }
        static void Resolved(uint status,IntPtr context,IntPtr result) {
            try {
                if(status!=0 || result==IntPtr.Zero)return;
                var i=(Instance)Marshal.PtrToStructure(result,typeof(Instance));
                if(i.ipv4==IntPtr.Zero)return;
                var bytes=new byte[4]; Marshal.Copy(i.ipv4,bytes,0,4);
                Emit(new{@event="found",name=Marshal.PtrToStringUni(i.name),host=new IPAddress(bytes).ToString(),port=i.port});
            }catch(Exception e){Emit(new{@event="error",message=e.Message});}
            finally {if(result!=IntPtr.Zero)DnsServiceFreeInstance(result); if(context!=IntPtr.Zero)((Pending)GCHandle.FromIntPtr(context).Target).Free();}
        }
        internal static int Run(int port,string label,int parentId) {
            uint interfaceIndex=0;
                var adapters=NetworkInterface.GetAllNetworkInterfaces().Where(n=>n.OperationalStatus==OperationalStatus.Up && n.NetworkInterfaceType!=NetworkInterfaceType.Loopback).OrderByDescending(n=>n.GetIPProperties().GatewayAddresses.Any(g=>g.Address.AddressFamily==AddressFamily.InterNetwork && !g.Address.Equals(IPAddress.Any)));
                IPAddress address=null;
                foreach(var adapter in adapters) {
                    address=adapter.GetIPProperties().UnicastAddresses.Select(a=>a.Address).FirstOrDefault(a=>a.AddressFamily==AddressFamily.InterNetwork && !a.ToString().StartsWith("169.254.") && !a.ToString().StartsWith("198.18."));
                    if(address!=null){interfaceIndex=(uint)adapter.GetIPProperties().GetIPv4Properties().Index;break;}
                }

            IntPtr cancel=Marshal.AllocHGlobal(IntPtr.Size);Marshal.WriteIntPtr(cancel,IntPtr.Zero);
            IntPtr queryName=Marshal.StringToHGlobalUni("_lanlet._tcp.local");
            var query=new Query{version=1,index=interfaceIndex,name=queryName,callback=browseCallback,context=new IntPtr(interfaceIndex)};
            uint result=DnsServiceBrowse(ref query,cancel);
            if(result!=9506 && result!=0){Emit(new{@event="error",message="DnsServiceBrowse: "+result});return 1;}
            var registration=new Registration();
            if(port>0) {
                registration.version=1;registration.index=interfaceIndex;registration.callback=registerCallback;
                IntPtr ip4=IntPtr.Zero;
                if(address!=null){ip4=Marshal.AllocHGlobal(4);Marshal.Copy(address.GetAddressBytes(),0,ip4,4);}
                registration.instance=DnsServiceConstructInstance(label.Replace("\\","\\092").Replace(".","\\046")+"._lanlet._tcp.local",Environment.MachineName+".local",ip4,IntPtr.Zero,(ushort)port,0,0,1,new[]{"version"},new[]{"1"});
                if(ip4!=IntPtr.Zero)Marshal.FreeHGlobal(ip4);
                result=DnsServiceRegister(ref registration,IntPtr.Zero);
                if(result!=9506 && result!=0)Emit(new{@event="error",message="DnsServiceRegister: "+result});
            }
            // Parent owns the pipe. EOF causes automatic deregistration at exit.
            using(var watchdog=parentId>0 ? new System.Threading.Timer(_=>{
                try { if(Process.GetProcessById(parentId).HasExited)Environment.Exit(0); }
                catch(ArgumentException){Environment.Exit(0);}
            },null,2000,2000) : null) { Console.ReadLine(); }
            DnsServiceBrowseCancel(cancel);
            if(registration.instance!=IntPtr.Zero) DnsServiceDeRegister(ref registration,IntPtr.Zero);
            Thread.Sleep(300);
            return 0;
        }
    }
}
