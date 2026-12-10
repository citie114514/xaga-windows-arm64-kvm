using System;
using System.Collections.Generic;
using System.Net;
using System.Net.Sockets;
using System.Threading;

class PortScan
{
    static int openCount = 0;
    static List<int> openPorts = new List<int>();
    static object gate = new object();

    static void Main(string[] args)
    {
        if (args.Length < 2)
        {
            Console.WriteLine("usage: portscan <ip> <startPort> <endPort> [timeoutMs] [concurrency]");
            return;
        }
        string ip = args[0];
        int start = int.Parse(args[1]);
        int end = int.Parse(args[2]);
        int timeout = args.Length > 3 ? int.Parse(args[3]) : 600;
        int conc = args.Length > 4 ? int.Parse(args[4]) : 512;

        IPAddress addr = IPAddress.Parse(ip);
        Console.WriteLine("scan " + ip + " " + start + "-" + end + " timeout=" + timeout + "ms conc=" + conc);

        int next = start;
        int total = end - start + 1;
        int done = 0;

        for (int i = 0; i < conc; i++)
        {
            ThreadPool.QueueUserWorkItem(delegate(object state)
            {
                while (true)
                {
                    int port;
                    lock (gate)
                    {
                        if (next > end) break;
                        port = next++;
                    }
                    bool ok = TryConnect(addr, port, timeout);
                    if (ok)
                    {
                        lock (gate)
                        {
                            openPorts.Add(port);
                            openCount++;
                            Console.WriteLine("  OPEN " + port);
                        }
                    }
                    lock (gate) { done++; }
                }

            }, i);
        }

        while (true) { int d; lock (gate) { d = done; } if (d >= total) break; Thread.Sleep(50); }
        openPorts.Sort();
        Console.WriteLine("done. scanned=" + total + " open=" + openCount);
        if (openPorts.Count > 0)
        {
            Console.WriteLine("OPEN_LIST=" + string.Join(",", openPorts.ConvertAll(p => p.ToString()).ToArray()));
        }
    }

    static bool TryConnect(IPAddress addr, int port, int timeoutMs)
    {
        Socket s = null;
        try
        {
            s = new Socket(AddressFamily.InterNetwork, SocketType.Stream, ProtocolType.Tcp);
            s.Blocking = false;
            try
            {
                s.Connect(new IPEndPoint(addr, port));
                return true;
            }
            catch (SocketException se)
            {
                if (se.SocketErrorCode == SocketError.WouldBlock ||
                    se.SocketErrorCode == SocketError.InProgress ||
                    se.SocketErrorCode == SocketError.NoBufferSpaceAvailable)
                {
                    if (s.Poll(timeoutMs * 1000, SelectMode.SelectWrite))
                    {
                        try { return s.Connected; }
                        catch { return false; }
                    }
                    return false;
                }
                return false;
            }
        }
        catch
        {
            return false;
        }
        finally
        {
            if (s != null) { try { s.Close(); } catch { } }
        }
    }
}
