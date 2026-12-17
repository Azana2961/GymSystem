using System;
using System.Diagnostics;
using System.IO;
using System.Net;
using System.Threading;

namespace LaFitness
{
    class Program
    {
        private static string _logFilePath = null;

        private static void Log(string message)
        {
            try
            {
                if (string.IsNullOrEmpty(_logFilePath))
                {
                    string appData = Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData);
                    string dataDir = Path.Combine(appData, "LaFitnessGym");
                    if (!Directory.Exists(dataDir)) Directory.CreateDirectory(dataDir);
                    _logFilePath = Path.Combine(dataDir, "server_error.log");
                }
                File.AppendAllText(_logFilePath, string.Format("[{0:yyyy-MM-dd HH:mm:ss}] [Launcher] {1}\r\n", DateTime.Now, message));
            }
            catch { }
        }

        private static void KillOrphanedNode(string nodeExePath)
        {
            try
            {
                string cleanTarget = Path.GetFullPath(nodeExePath).ToLowerInvariant();
                foreach (Process p in Process.GetProcessesByName("node"))
                {
                    try
                    {
                        string pPath = Path.GetFullPath(p.MainModule.FileName).ToLowerInvariant();
                        if (pPath == cleanTarget)
                        {
                            Log("Terminating orphaned node process ID: " + p.Id);
                            p.Kill();
                            p.WaitForExit(1000);
                        }
                    }
                    catch { }
                }
            }
            catch (Exception ex)
            {
                Log("Warning checking orphaned node processes: " + ex.Message);
            }
        }

        private static bool IsServerResponding()
        {
            try
            {
                HttpWebRequest req = (HttpWebRequest)WebRequest.Create("http://127.0.0.1:5000/api/health");
                req.Timeout = 800;
                req.Method = "GET";
                using (HttpWebResponse res = (HttpWebResponse)req.GetResponse())
                {
                    return res.StatusCode == HttpStatusCode.OK;
                }
            }
            catch
            {
                return false;
            }
        }

        [STAThread]
        static void Main(string[] args)
        {
            string baseDir = AppDomain.CurrentDomain.BaseDirectory;
            string nodeExe = Path.Combine(baseDir, "runtime", "node.exe");
            string serverJs = Path.Combine(baseDir, "backend", "server.js");
            string flutterExe = Path.Combine(baseDir, "gym_system.exe");

            Log("Starting Lá Fitness Gym Launcher from: " + baseDir);

            if (!File.Exists(nodeExe))
            {
                nodeExe = "node"; // fallback to system PATH
            }

            Process backendProc = null;

            if (File.Exists(serverJs))
            {
                // 1. Clean any stuck node process from previous run
                if (File.Exists(nodeExe))
                {
                    KillOrphanedNode(nodeExe);
                }

                // 2. Launch node backend with output redirection for diagnosis
                try
                {
                    ProcessStartInfo psiBackend = new ProcessStartInfo
                    {
                        FileName = nodeExe,
                        Arguments = "\"" + serverJs + "\"",
                        WorkingDirectory = Path.Combine(baseDir, "backend"),
                        CreateNoWindow = true,
                        UseShellExecute = false,
                        WindowStyle = ProcessWindowStyle.Hidden,
                        RedirectStandardOutput = true,
                        RedirectStandardError = true
                    };

                    backendProc = new Process();
                    backendProc.StartInfo = psiBackend;
                    backendProc.OutputDataReceived += (sender, e) =>
                    {
                        if (!string.IsNullOrEmpty(e.Data)) Log("[Node Out] " + e.Data);
                    };
                    backendProc.ErrorDataReceived += (sender, e) =>
                    {
                        if (!string.IsNullOrEmpty(e.Data)) Log("[Node Err] " + e.Data);
                    };

                    backendProc.Start();
                    backendProc.BeginOutputReadLine();
                    backendProc.BeginErrorReadLine();

                    Log("Backend process started (PID: " + backendProc.Id + ")");

                    // 3. Wait up to 3 seconds for backend to respond to health ping
                    for (int i = 0; i < 15; i++)
                    {
                        if (backendProc.HasExited)
                        {
                            Log("ERROR: Backend process exited immediately with code: " + backendProc.ExitCode);
                            break;
                        }
                        if (IsServerResponding())
                        {
                            Log("Backend server responded OK on port 5000 in " + ((i + 1) * 200) + "ms");
                            break;
                        }
                        Thread.Sleep(200);
                    }
                }
                catch (Exception ex)
                {
                    Log("FATAL: Failed to start backend process: " + ex.ToString());
                }
            }
            else
            {
                Log("WARNING: server.js not found at: " + serverJs);
            }

            // 4. Launch Flutter Frontend UI
            try
            {
                if (File.Exists(flutterExe))
                {
                    ProcessStartInfo psiFrontend = new ProcessStartInfo
                    {
                        FileName = flutterExe,
                        WorkingDirectory = baseDir,
                        UseShellExecute = true,
                        WindowStyle = ProcessWindowStyle.Maximized
                    };

                    Process frontendProc = Process.Start(psiFrontend);
                    if (frontendProc != null)
                    {
                        frontendProc.WaitForExit();
                    }
                }
                else
                {
                    Log("FATAL: gym_system.exe not found at: " + flutterExe);
                }
            }
            catch (Exception ex)
            {
                Log("FATAL: Error running frontend UI: " + ex.ToString());
            }
            finally
            {
                if (backendProc != null && !backendProc.HasExited)
                {
                    try
                    {
                        Log("Stopping backend process (PID: " + backendProc.Id + ")");
                        backendProc.Kill();
                    }
                    catch { }
                }
                Log("Launcher finished.");
            }
        }
    }
}
