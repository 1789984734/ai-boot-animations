// This file is subject to the terms and conditions defined
// in file 'LICENSE', which is part of this source code package.

// Compiled into the bundled DepotDownloader. Keep limits in sync with SteamWorkshop.swift.
using System;
using System.Collections.Generic;
using System.IO;
using System.IO.Compression;
using System.Linq;
using System.Net.Http;
using System.Threading;
using System.Threading.Tasks;
using SteamKit2;
using SteamKit2.CDN;

namespace DepotDownloader
{
    internal static class WorkshopPolicy
    {
        internal const long MaxBytes = 2L * 1024 * 1024 * 1024;
        internal const int MaxJson = 1024 * 1024;
        internal const int MaxChunk = 8 * 1024 * 1024;
        internal const string Limit = "WORKSHOP_LIMIT";
        internal const string Blocked = "WORKSHOP_BLOCKED";
        internal const string UnsafeFile = "WORKSHOP_UNSAFE_FILE";

        internal static bool IsProject(string path) =>
            Path.GetFileName(path).Equals("project.json", StringComparison.OrdinalIgnoreCase);

        internal static bool IsEligible(string path)
        {
            if (string.IsNullOrEmpty(path) || path.Length > 1024 || path.Contains(':') ||
                path.Any(c => char.IsControl(c) || c is '\u2028' or '\u2029'))
                return false;
            var parts = path.Split('/');
            return parts.Length <= 16 && parts.All(part => part.Length > 0 && !part.StartsWith('.')) &&
                (IsProject(path) || path.EndsWith(".mp4", StringComparison.OrdinalIgnoreCase));
        }

        internal static void Protect(string path)
        {
            if (!OperatingSystem.IsWindows())
                File.SetUnixFileMode(path, UnixFileMode.UserRead | UnixFileMode.UserWrite);
        }

        private static bool IsContentHost(string host)
        {
            if (string.IsNullOrEmpty(host) || Uri.CheckHostName(host) != UriHostNameType.Dns)
                return false;
            return host.EndsWith(".steamcontent.com", StringComparison.OrdinalIgnoreCase)
                || host.EndsWith(".steamusercontent.com", StringComparison.OrdinalIgnoreCase)
                || host.EndsWith(".steamstatic.com", StringComparison.OrdinalIgnoreCase)
                || host.Equals("steamuserimages-a.akamaihd.net", StringComparison.OrdinalIgnoreCase);
        }

        internal static bool IsServer(Server server) =>
            !server.UseAsProxy && server.Protocol == Server.ConnectionProtocol.HTTPS && server.Port == 443
            && IsContentHost(server.Host) && IsContentHost(server.VHost);

        internal static bool Allowed(Uri uri, bool allowApi) =>
            uri is { IsAbsoluteUri: true, Scheme: "https", Port: 443, UserInfo.Length: 0, Fragment.Length: 0 }
            && (IsContentHost(uri.IdnHost) || (allowApi && uri.IdnHost == "api.steampowered.com"));

        internal static async Task DownloadAsync(HttpClient client, string url, string name, string path)
        {
            if (!Uri.TryCreate(url, UriKind.Absolute, out var uri) || !Allowed(uri, false))
                throw new ContentDownloaderException(Blocked);
            using var timeout = new CancellationTokenSource(TimeSpan.FromMinutes(30));
            using var response = await client.GetAsync(uri, HttpCompletionOption.ResponseHeadersRead, timeout.Token);
            response.EnsureSuccessStatusCode();
            var maximum = IsProject(name) ? MaxJson : MaxBytes;
            if (response.Content.Headers.ContentLength > maximum)
                throw new ContentDownloaderException(Limit);
            using var input = await response.Content.ReadAsStreamAsync(timeout.Token);
            using var file = new FileStream(path, FileMode.CreateNew, FileAccess.Write, FileShare.None);
            Protect(path);
            await CopyLimitedAsync(input, file, maximum, timeout.Token);
        }

        internal static async Task CopyLimitedAsync(Stream input, Stream output, long remaining, CancellationToken token)
        {
            var buffer = new byte[65536];
            int count;
            while ((count = await input.ReadAsync(buffer, token)) != 0)
            {
                if (count > remaining)
                    throw new ContentDownloaderException(Limit);
                remaining -= count;
                await output.WriteAsync(buffer.AsMemory(0, count), token);
            }
        }
    }

    // One budget per import, shared by all its depots. Validate before creating files or renting chunk buffers.
    internal sealed class WorkshopBudget
    {
        private readonly HashSet<string> names = new(StringComparer.OrdinalIgnoreCase);
        private ulong remaining = WorkshopPolicy.MaxBytes;
        private ulong compressedRemaining = WorkshopPolicy.MaxBytes;

        internal void Reserve(DepotManifest.FileData file)
        {
            var name = file.FileName.Replace('\\', '/');
            if (!WorkshopPolicy.IsEligible(name) || !string.IsNullOrEmpty(file.LinkTarget)
                || (file.Flags & (EDepotFileFlag.Symlink | EDepotFileFlag.Directory)) != 0
                || !names.Add(name.Normalize()))
                throw new ContentDownloaderException(WorkshopPolicy.UnsafeFile);
            if (names.Count > 16 || file.TotalSize > remaining || file.Chunks.Count > 16384
                || (WorkshopPolicy.IsProject(name) && file.TotalSize > WorkshopPolicy.MaxJson))
                throw new ContentDownloaderException(WorkshopPolicy.Limit);
            remaining -= file.TotalSize;
            ulong offset = 0;
            foreach (var chunk in file.Chunks.OrderBy(c => c.Offset))
            {
                if (chunk.UncompressedLength is 0 or > WorkshopPolicy.MaxChunk
                    || chunk.CompressedLength is 0 or > WorkshopPolicy.MaxChunk
                    || chunk.CompressedLength > compressedRemaining)
                    throw new ContentDownloaderException(WorkshopPolicy.Limit);
                if (chunk.Offset != offset || chunk.UncompressedLength > file.TotalSize - offset)
                    throw new ContentDownloaderException(WorkshopPolicy.UnsafeFile);
                offset += chunk.UncompressedLength;
                compressedRemaining -= chunk.CompressedLength;
            }
            if (offset != file.TotalSize)
                throw new ContentDownloaderException(WorkshopPolicy.UnsafeFile);
        }
    }

    // Shared by SteamKit's Web API and CDN clients, and the direct file_url download path.
    internal sealed class SteamHttpHandler(HttpMessageHandler inner) : DelegatingHandler(inner)
    {
        protected override async Task<HttpResponseMessage> SendAsync(HttpRequestMessage request, CancellationToken token)
        {
            var uri = request.RequestUri;
            if (!WorkshopPolicy.Allowed(uri, true))
                throw new ContentDownloaderException(WorkshopPolicy.Blocked);
            var response = await base.SendAsync(request, token);
            try
            {
                if ((int)response.StatusCode is >= 300 and < 400)
                    throw new ContentDownloaderException(WorkshopPolicy.Blocked);
                if (response.IsSuccessStatusCode && uri.AbsolutePath.StartsWith("/depot/", StringComparison.Ordinal))
                {
                    if (uri.AbsolutePath.Contains("/manifest/", StringComparison.Ordinal))
                        await CheckManifestAsync(response.Content, token);
                    else if (response.Content.Headers.ContentLength > WorkshopPolicy.MaxChunk)
                        throw new ContentDownloaderException(WorkshopPolicy.Limit);
                }
                return response;
            }
            catch
            {
                response.Dispose();
                throw;
            }
        }

        private static async Task CheckManifestAsync(HttpContent content, CancellationToken token)
        {
            const int maximum = 8 * 1024 * 1024;
            if (content.Headers.ContentLength > maximum)
                throw new ContentDownloaderException(WorkshopPolicy.Limit);
            try
            {
                await content.LoadIntoBufferAsync(maximum, token);
            }
            catch (HttpRequestException ex) when (ex.HttpRequestError == HttpRequestError.ConfigurationLimitExceeded)
            {
                throw new ContentDownloaderException(WorkshopPolicy.Limit);
            }
            using var data = new MemoryStream(await content.ReadAsByteArrayAsync(token));
            using var zip = new ZipArchive(data, ZipArchiveMode.Read);
            if (zip.Entries.Count != 1 || zip.Entries[0].Length > 32 * 1024 * 1024)
                throw new ContentDownloaderException(WorkshopPolicy.Limit);
        }
    }
}
