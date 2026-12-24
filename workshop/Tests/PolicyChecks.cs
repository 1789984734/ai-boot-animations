// This file is subject to the terms and conditions defined
// in file 'LICENSE', which is part of this source code package.

using System;
using System.IO;
using System.Net;
using System.Net.Http;
using System.Threading;
using System.Threading.Tasks;
using SteamKit2;

namespace DepotDownloader
{
    internal static class PolicyChecks
    {
        private sealed class Redirect : HttpMessageHandler
        {
            protected override Task<HttpResponseMessage> SendAsync(HttpRequestMessage request, CancellationToken token)
                => Task.FromResult(new HttpResponseMessage(HttpStatusCode.Found)
                {
                    Headers = { Location = new Uri("https://example.invalid/") }
                });
        }

        private static void Check(bool success)
        {
            if (!success) throw new Exception("workshop policy check failed");
        }

        private static void Reject(Action action, string reason)
        {
            try { action(); }
            catch (ContentDownloaderException error) when (error.Message == reason) { return; }
            throw new Exception("expected " + reason);
        }

        private static DepotManifest.FileData Entry(string path, ulong size, ulong offset = 0)
        {
            var file = new DepotManifest.FileData(path, [], EDepotFileFlag.Executable, size, [], null, false, 1);
            file.Chunks.Add(new DepotManifest.ChunkData(new byte[20], 0, offset, 12, (uint)size));
            return file;
        }

        private static void CheckFiles()
        {
            Check(WorkshopPolicy.IsEligible("壁纸/测试.MP4"));
            foreach (var path in new[] { "../a.mp4", "/x.mp4", "./b.mp4", ".DepotDownloader/x.mp4", "x.app", "a\n.mp4" })
                Check(!WorkshopPolicy.IsEligible(path));
            var budget = new WorkshopBudget();
            for (var index = 0; index < 16; index++) budget.Reserve(Entry($"{index}.mp4", 50));
            Reject(() => budget.Reserve(Entry("17.mp4", 1)), WorkshopPolicy.Limit);
            Reject(() => new WorkshopBudget().Reserve(Entry("project.json", 1_048_577)), WorkshopPolicy.Limit);
            Reject(() => new WorkshopBudget().Reserve(Entry("x.mp4", 2_147_483_649)), WorkshopPolicy.Limit);
            Reject(() => new WorkshopBudget().Reserve(Entry("x.mp4", 25, 10)), WorkshopPolicy.UnsafeFile);
            Reject(() => new WorkshopBudget().Reserve(Entry("x.mp4", 25, ulong.MaxValue)), WorkshopPolicy.UnsafeFile);
            var link = new DepotManifest.FileData("x.mp4", [], EDepotFileFlag.Symlink, 0, [], "target", false, 0);
            Reject(() => new WorkshopBudget().Reserve(link), WorkshopPolicy.UnsafeFile);
        }

        private static void CheckNetwork()
        {
            const string url = "https://cache1.steamcontent.com/depot/431960/chunk/1";
            Check(WorkshopPolicy.Allowed(new Uri(url), false));
            Check(WorkshopPolicy.Allowed(new Uri("https://api.steampowered.com/"), true));
            foreach (var address in new[] { "http://cache1.steamcontent.com", "https://api.steampowered.com",
                "https://abc.steamcontent.com.invalid", "https://127.0.0.1/", "https://cache1.steamcontent.com:444/",
                "https://other@cache1.steamcontent.com", "https://notsteamcontent.com", "file:///tmp/test.mp4" })
                Check(!WorkshopPolicy.Allowed(new Uri(address), false));
            using var client = new HttpClient(new SteamHttpHandler(new Redirect()));
            Reject(() => client.GetAsync(url).GetAwaiter().GetResult(), WorkshopPolicy.Blocked);
            using var input = new MemoryStream(new byte[101]);
            using var output = new MemoryStream();
            Reject(() => WorkshopPolicy.CopyLimitedAsync(input, output, 100, default).GetAwaiter().GetResult(),
                WorkshopPolicy.Limit);
            Check(output.Length <= 100);
        }

        private static void CheckSession()
        {
            const string path = "test-account.config";
            ContentDownloader.Config.RememberPassword = true;
            AccountSettingsStore.LoadFromFile(path);
            AccountSettingsStore.Instance.LoginTokens["test"] = "fixture";
            AccountSettingsStore.Save();
            var expected = File.ReadAllBytes(path);
            AccountSettingsStore.Instance = null;
            ContentDownloader.Config.RememberPassword = false;
            AccountSettingsStore.LoadFromFile(path);
            Check(AccountSettingsStore.Instance.LoginTokens.Count == 0);
            AccountSettingsStore.Save();
            Check(expected.AsSpan().SequenceEqual(File.ReadAllBytes(path)));
            File.Delete(path);
            AccountSettingsStore.Save();
            Check(!File.Exists(path));
        }

        public static void Main()
        {
            CheckFiles();
            CheckNetwork();
            CheckSession();
            Console.WriteLine("Manifest, stream, URL, redirect and session checks passed");
        }
    }
}
