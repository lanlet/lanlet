// Compile with desktop/windows/Lanlet.cs and /main:WindowsActivationTests.
// Exercises native protocol without starting a tray/core or changing user settings.
using System;
using System.Collections;
using System.IO;
using System.IO.Pipes;
using System.Reflection;
using System.Security.AccessControl;
using System.Security.Principal;
using System.Text;
using System.Threading;
using Microsoft.Win32;

static class WindowsActivationTests {
    static Type Native=typeof(Lanlet);
    static int assertions;
    static object Call(string name,params object[] args) {
        try { return Native.GetMethod(name,BindingFlags.NonPublic|BindingFlags.Static).Invoke(null,args); }
        catch(TargetInvocationException error) { throw error.InnerException; }
    }
    static object Field(string name) { return Native.GetField(name,BindingFlags.NonPublic|BindingFlags.Static).GetValue(null); }
    static void Set(string name,object value) { Native.GetField(name,BindingFlags.NonPublic|BindingFlags.Static).SetValue(null,value); }
    static void Check(bool condition,string name) { if(!condition) throw new Exception(name);assertions++; }
    static void Reject(string input) {
        try { Call("ParseActivation",input);throw new Exception("Accepted invalid activation: "+input); }
        catch(InvalidDataException) { assertions++; }
        catch(ArgumentException) { assertions++; }
    }
    static int Count() { return (int)Field("Activations").GetType().GetProperty("Count").GetValue(Field("Activations"),null); }
    static void Clear() { Field("Activations").GetType().GetMethod("Clear").Invoke(Field("Activations"),null);((IDictionary)Field("RecentActivations")).Clear(); }
    static void LegacyCompositionTests() {
        string root=Path.Combine(Path.GetTempPath(),"lanlet-composition-"+Guid.NewGuid().ToString("N"));
        string assets=Path.Combine(root,"desktop"),packs=Path.Combine(assets,"packs"),data=Path.Combine(root,"data");
        Directory.CreateDirectory(packs);Directory.CreateDirectory(data);
        var json=new System.Web.Script.Serialization.JavaScriptSerializer();
        var socket=new System.Net.Sockets.TcpListener(System.Net.IPAddress.Loopback,0);socket.Start();
        try {
            int port=((System.Net.IPEndPoint)socket.LocalEndpoint).Port;
            var process=System.Diagnostics.Process.GetCurrentProcess();
            var type=Native.GetNestedType("LegacyOwner",BindingFlags.NonPublic);
            var owner=Activator.CreateInstance(type,true);
            foreach(var pair in new System.Collections.Generic.Dictionary<string,object>{{"Folder",root},{"Data",data},{"TrayId",process.Id},{"CoreId",process.Id},{"Started",process.StartTime}})
                type.GetField(pair.Key,BindingFlags.NonPublic|BindingFlags.Instance).SetValue(owner,pair.Value);
            var request=Call("ParseActivation",json.Serialize(new {kind="edition",assetsPath=assets}));
            File.WriteAllText(Path.Combine(packs,"target.zip"),"installed target fixture bytes");
            File.WriteAllText(Path.Combine(packs,"bonus.zip"),"installed bonus fixture bytes");
            string targetDigest=(string)Call("FileDigest",Path.Combine(packs,"target.zip"));
            string bonusDigest=(string)Call("FileDigest",Path.Combine(packs,"bonus.zip"));
            var target=new System.Collections.Generic.Dictionary<string,object>{{"id","target"},{"version","1.0.0"},{"digest",targetDigest},{"asset","assets/packs/target.zip"},{"port",port}};
            var bonus=new System.Collections.Generic.Dictionary<string,object>{{"id","bonus"},{"version","1.0.0"},{"digest",bonusDigest},{"asset","assets/packs/bonus.zip"},{"port",port}};
            var entries=new object[]{target,bonus};
            var index=new System.Collections.Generic.Dictionary<string,object>{{"target",target}};
            Action<string> save=first=>{
                File.WriteAllText(Path.Combine(packs,"preloads.json"),json.Serialize(new {schema=1,firstLaunch=first,packs=entries}));
                File.WriteAllText(Path.Combine(data,"installed.json"),json.Serialize(index));
            };
            Func<bool> ready=()=> (bool)Call("LegacyCanOpen",owner,data,request,null,0);
            save(null);Check(!ready(),"legacy custom standard cannot hide an uninstalled companion");
            save("target");Check(!ready(),"legacy matching target cannot hide an uninstalled companion");
            index["bonus"]=new System.Collections.Generic.Dictionary<string,object>(bonus);save("target");
            Check(ready(),"legacy complete exact composition may open target");
            save(null);Check(ready(),"legacy complete exact composition may open home");
            ((System.Collections.Generic.Dictionary<string,object>)index["bonus"])["version"]="0.9.0";save(null);
            Check(!ready(),"legacy outdated companion requires handoff");
            index.Remove("bonus");
            File.WriteAllText(Path.Combine(data,"desktop-preloads-v1.json"),json.Serialize(new {schema=1,seen=new {bonus=true,target=true}}));
            save("target");Check(ready(),"legacy intentionally removed companion stays removed");
            index.Remove("target");save("target");Check(!ready(),"legacy requested removed target requires handoff");
            index["target"]=target;bonus["asset"]="assets/packs/../bonus.zip";save("target");
            Check(!ready(),"legacy traversal in any companion rejected");
            bonus["asset"]="assets/packs/bonus.zip";bonus["id"]="target";save("target");
            Check(!ready(),"legacy duplicate declared IDs rejected");
            bonus["id"]="bonus";File.WriteAllText(Path.Combine(packs,"bonus.zip"),"modified");save("target");
            Check(!ready(),"legacy corrupt companion archive rejected even if intentionally removed");
        } finally { socket.Stop();Directory.Delete(root,true); }
    }
    static bool StartupFlag(object state,string name) {
        return (bool)state.GetType().GetField(name,BindingFlags.NonPublic|BindingFlags.Instance).GetValue(state);
    }
    static string StartupCommand(string executable,string data,int manager,int catalog,bool legacy) {
        string command=(string)Call("Quote",executable)+" --data "+(string)Call("Quote",data)+" --port "+manager+" --catalog-port "+catalog;
        return legacy ? command : command+" --autostart";
    }
    static object StartupState(string data) { return Call("GetStartupState",data); }
    static void StartupTests() {
        string id=Guid.NewGuid().ToString("N");
        string root=@"Software\Lanlet\Tests\"+id,run=root+@"\Run",approved=root+@"\StartupApproved";
        string data=Path.Combine(Path.GetTempPath(),"lanlet startup profile "+id);
        string otherData=Path.Combine(Path.GetTempPath(),"lanlet other profile "+id);
        string oldDirectory=Path.Combine(Path.GetTempPath(),"LanletRuntime","old-"+id);
        string newDirectory=Path.Combine(Path.GetTempPath(),"LanletRuntime","new-"+id);
        string oldExe=Path.Combine(oldDirectory,"Lanlet.Tray.exe"),newExe=Path.Combine(newDirectory,"Lanlet.Tray.exe");
        Directory.CreateDirectory(oldDirectory);Directory.CreateDirectory(newDirectory);File.WriteAllText(oldExe,"");File.WriteAllText(newExe,"");
        Set("StartupRunKeyPath",run);Set("StartupApprovedKeyPath",approved);
        try {
            var state=StartupState(data);
            Check(!StartupFlag(state,"enabled") && StartupFlag(state,"available") && !StartupFlag(state,"registered"),"absent startup is available and off");
            Check(Registry.CurrentUser.OpenSubKey(run)==null,"status performs no registry write");

            using(var key=Registry.CurrentUser.CreateSubKey(run)) {
                key.SetValue("Foreign","must remain");
                key.SetValue("Lanlet",StartupCommand(oldExe,otherData,19431,19430,false));
            }
            using(var key=Registry.CurrentUser.CreateSubKey(approved)) key.SetValue("Lanlet",new byte[]{3,0,0,0,9,9,9,9},RegistryValueKind.Binary);
            state=StartupState(data);
            Check(!StartupFlag(state,"enabled") && !StartupFlag(state,"available") && !StartupFlag(state,"registered"),"other profile is not owned");
            Call("DisableStartup",data);
            using(var key=Registry.CurrentUser.OpenSubKey(run,true)) {
                Check((string)key.GetValue("Lanlet")==StartupCommand(oldExe,otherData,19431,19430,false),"disable preserves another profile");
                Check((string)key.GetValue("Foreign")=="must remain","disable preserves another Run value");
                key.SetValue("Lanlet","\"C:\\Windows\\notepad.exe\"");
            }
            Call("DisableStartup",data);
            using(var key=Registry.CurrentUser.OpenSubKey(run)) Check((string)key.GetValue("Lanlet")=="\"C:\\Windows\\notepad.exe\"","disable preserves foreign command using Lanlet name");
            using(var key=Registry.CurrentUser.OpenSubKey(approved)) Check(((byte[])key.GetValue("Lanlet"))[4]==9,"disable preserves StartupApproved metadata of current foreign owner");

            using(var key=Registry.CurrentUser.OpenSubKey(run,true)) key.SetValue("Lanlet",StartupCommand(oldExe,data,19431,19430,true));
            using(var key=Registry.CurrentUser.CreateSubKey(approved)) key.SetValue("Lanlet",new byte[]{2,0,0,0,0,0,0,0,0,0,0,0},RegistryValueKind.Binary);
            state=StartupState(data);
            Check(StartupFlag(state,"enabled") && StartupFlag(state,"available") && StartupFlag(state,"registered"),"legacy owned startup is enabled");
            Call("MigrateStartup",data,newExe);
            using(var key=Registry.CurrentUser.OpenSubKey(run)) {
                string migrated=(string)key.GetValue("Lanlet");
                Check(migrated==StartupCommand(newExe,data,19431,19430,false),"manual upgrade migrates owned path and legacy flag");
                Check((string)key.GetValue("Foreign")=="must remain","upgrade preserves another Run value");
            }
            using(var key=Registry.CurrentUser.OpenSubKey(run,true)) key.SetValue("Lanlet",StartupCommand(newExe,data,19431,19430,true),RegistryValueKind.String);
            Call("MigrateStartup",data,newExe);
            using(var key=Registry.CurrentUser.OpenSubKey(run)) Check((string)key.GetValue("Lanlet")==StartupCommand(newExe,data,19431,19430,false),"in-place upgrade adds missing autostart flag");

            using(var key=Registry.CurrentUser.OpenSubKey(run,true)) key.SetValue("Lanlet",StartupCommand(oldExe,data,19431,19430,false));
            using(var key=Registry.CurrentUser.OpenSubKey(approved,true)) key.SetValue("Lanlet",new byte[]{3,0,0,0,1,2,3,4,5,6,7,8},RegistryValueKind.Binary);
            state=StartupState(data);
            Check(!StartupFlag(state,"enabled") && StartupFlag(state,"available") && StartupFlag(state,"registered"),"Windows-disabled owned startup is registered but ineffective");
            Call("MigrateStartup",data,newExe);
            using(var key=Registry.CurrentUser.OpenSubKey(run)) Check((string)key.GetValue("Lanlet")==StartupCommand(oldExe,data,19431,19430,false),"upgrade never silently re-enables or migrates OS-disabled entry");

            Call("EnableStartup",data,20431,20430,newExe);
            state=StartupState(data);
            Check(StartupFlag(state,"enabled") && StartupFlag(state,"registered"),"explicit enable restores effective startup");
            using(var key=Registry.CurrentUser.OpenSubKey(approved)) Check(key.GetValue("Lanlet")==null,"enable clears stale OS-disabled metadata");
            using(var key=Registry.CurrentUser.OpenSubKey(run)) {
                Check((string)key.GetValue("Lanlet")==StartupCommand(newExe,data,20431,20430,false),"enable writes trusted current tray and selected ports");
                Check(key.GetValueKind("Lanlet")==RegistryValueKind.String,"enable writes a REG_SZ startup command");
            }

            var denySetValue=new RegistryAccessRule(WindowsIdentity.GetCurrent().User,RegistryRights.SetValue,InheritanceFlags.None,PropagationFlags.None,AccessControlType.Deny);
            using(var key=Registry.CurrentUser.OpenSubKey(run,true)) {
                var security=key.GetAccessControl();security.AddAccessRule(denySetValue);key.SetAccessControl(security);
            }
            try {
                bool denied=false;try { Call("DisableStartup",data); } catch(UnauthorizedAccessException) { denied=true; } catch(System.Security.SecurityException) { denied=true; }
                Check(denied,"access denied is returned instead of reporting a successful disable");
                state=StartupState(data);
                Check(StartupFlag(state,"enabled") && StartupFlag(state,"registered"),"readback remains accurate after denied cleanup");
                using(var key=Registry.CurrentUser.OpenSubKey(run)) Check((string)key.GetValue("Lanlet")==StartupCommand(newExe,data,20431,20430,false),"denied cleanup leaves the owned REG_SZ intact");
            } finally {
                using(var key=Registry.CurrentUser.OpenSubKey(run,RegistryKeyPermissionCheck.ReadWriteSubTree,RegistryRights.ReadPermissions|RegistryRights.ChangePermissions)) {
                    var security=key.GetAccessControl();security.RemoveAccessRuleSpecific(denySetValue);key.SetAccessControl(security);
                }
            }

            using(var key=Registry.CurrentUser.OpenSubKey(approved,true)) key.SetValue("Lanlet",new byte[]{3,0,0,0},RegistryValueKind.Binary);
            Call("DisableStartup",data);
            using(var key=Registry.CurrentUser.OpenSubKey(approved,true)) key.SetValue("Lanlet",new byte[]{3,0,0,0},RegistryValueKind.Binary);
            state=StartupState(data);
            Check(!StartupFlag(state,"enabled") && StartupFlag(state,"available") && StartupFlag(state,"registered"),"orphaned StartupApproved residue remains visible for cleanup");
            Call("DisableStartup",data);Call("DisableStartup",data);
            state=StartupState(data);
            Check(!StartupFlag(state,"enabled") && StartupFlag(state,"available") && !StartupFlag(state,"registered"),"repeated disable leaves startup off and available");
            using(var key=Registry.CurrentUser.OpenSubKey(run)) {
                Check(key.GetValue("Lanlet")==null,"disable removes owned stale or current Run value");
                Check((string)key.GetValue("Foreign")=="must remain","disable still preserves foreign Run value");
            }
            using(var key=Registry.CurrentUser.OpenSubKey(approved)) Check(key.GetValue("Lanlet")==null,"disable removes owned StartupApproved residue");
        } finally {
            Set("StartupRunKeyPath",@"Software\Microsoft\Windows\CurrentVersion\Run");
            Set("StartupApprovedKeyPath",@"Software\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved\Run");
            Registry.CurrentUser.DeleteSubKeyTree(root,false);
            Directory.Delete(oldDirectory,true);Directory.Delete(newDirectory,true);
        }
    }
    static int Main(string[] args) {
        try {
            StartupTests();
            LegacyCompositionTests();
            var home=Call("ParseActivation","{\"kind\":\"home\"}");
            var edition=Call("ParseActivation","{\"kind\":\"edition\",\"assetsPath\":\"C:\\\\fixture\\\\desktop\"}");
            Reject("{\"kind\":\"open\",\"url\":\"https://example.invalid\"}");
            Reject("{\"kind\":\"home\",\"command\":\"calc.exe\"}");
            Reject("{\"kind\":\"edition\",\"assetsPath\":\"C:\\\\fixture\",\"owner\":true}");
            Reject("{\"kind\":\"home\",\"assetsPath\":\"C:\\\\fixture\"}");
            Reject("{\"kind\":\"edition\",\"assetsPath\":\"relative\"}");
            Reject("{\"kind\":\"edition\",\"assetsPath\":\"C:relative\"}");
            Reject("{\"kind\":\"edition\",\"assetsPath\":\"\\\\\\\\remote\\\\share\"}");
            Reject("{\"kind\":\"edition\",\"assetsPath\":\"https://example.invalid\"}");
            Reject("{\"kind\":\"edition\",\"assetsPath\":\"C:\\\\fixture\\nunsafe\"}");
            Call("QueueActivation",edition);Call("QueueActivation",edition);
            Check(Count()==1,"rapid edition duplicates coalesce");
            Call("QueueActivation",home);Check(Count()==2,"home remains separate from edition");
            Clear();
            Set("activeActivation",edition.GetType().GetProperty("Key",BindingFlags.NonPublic|BindingFlags.Instance).GetValue(edition,null));
            Call("QueueActivation",edition);Check(Count()==0,"in-flight duplicate coalesces");Set("activeActivation",null);
            var buffer=new MemoryStream();Call("WriteFrame",buffer,"valid");buffer.Position=0;
            Check((string)Call("ReadFrame",buffer)=="valid","bounded frame roundtrip");
            try { Call("ReadFrame",new MemoryStream(BitConverter.GetBytes(16385)));throw new Exception("oversized accepted"); } catch(InvalidDataException) { assertions++; }
            var socket=new System.Net.Sockets.TcpListener(System.Net.IPAddress.Loopback,0);socket.Start();
            try {
                int port=((System.Net.IPEndPoint)socket.LocalEndpoint).Port;
                int pid=System.Diagnostics.Process.GetCurrentProcess().Id;
                Check((bool)Call("OwnsListener",port,pid),"OS identifies actual listener owner");
                Check(!(bool)Call("OwnsListener",port,pid+1),"unrelated listener owner rejected");
            } finally { socket.Stop(); }
            string name="Lanlet.Test."+Guid.NewGuid().ToString("N");
            var listener=new Thread(()=>Call("Listen",name,WindowsIdentity.GetCurrent().User));listener.IsBackground=true;listener.Start();
            try {
                bool forwarded=false;for(int attempt=0;attempt<20 && !forwarded;attempt++) forwarded=(bool)Call("TryForward",name,edition);
                Check(forwarded,"request delivered while manager would still be starting");
                Check(Count()==1,"owner queued typed request");
                Check((bool)Call("TryForward",name,edition),"duplicate acknowledged");Check(Count()==1,"IPC duplicate coalesces");
                using(var pipe=new NamedPipeClientStream(".",name,PipeDirection.InOut,PipeOptions.Asynchronous)) {
                    pipe.Connect(3000);Call("WriteFrame",pipe,"{\"kind\":\"home\",\"url\":\"file:///bad\"}");
                    Check((string)Call("ReadFrame",pipe)=="invalid","IPC rejects arbitrary URI");
                }
            } finally {
                Set("stopping",true);var pipe=Field("listener") as IDisposable;if(pipe!=null)pipe.Dispose();
                Check(listener.Join(5000),"listener stops without orphan thread");
            }
            // Optional read-only check of a known running legacy fixture/user
            // profile. This calls no opener, event, request or mutation method.
            if(args.Length==2) {
                string data=(string)Call("CanonicalDirectory",args[0]);
                object owner=Call("FindLegacyOwner",data);Check(owner!=null,"legacy identity found");
                var request=Call("ParseActivation","{\"kind\":\"edition\",\"assetsPath\":"+new System.Web.Script.Serialization.JavaScriptSerializer().Serialize(args[1])+"}");
                var parameters=new object[]{owner,data,request,null,0};
                bool compatible=(bool)Native.GetMethod("LegacyCanOpen",BindingFlags.NonPublic|BindingFlags.Static).Invoke(null,parameters);
                Check(compatible,"legacy exact digest and listener identity verified");
                Console.WriteLine("Legacy read-only compatibility verified: "+owner+"; game port="+parameters[4]);
            }
            Console.WriteLine("PASS Windows activation assertions="+assertions);return 0;
        } catch(Exception error) { Console.Error.WriteLine(error);return 1; }
    }
}
