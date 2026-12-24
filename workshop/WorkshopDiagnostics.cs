// This file is subject to the terms and conditions defined
// in file 'LICENSE', which is part of this source code package.

using System;
using System.IO;
using System.Net.Http;
using System.Net.Sockets;
using SteamKit2;
using SteamKit2.Authentication;

namespace DepotDownloader;

// The pipe also carries live authentication prompts. Never persist it, exception messages or console output.
internal static class WorkshopDiagnostics
{
    internal static TextWriter Pipe { get; private set; } = Console.Out;

    internal static void Begin()
    {
        Pipe = Console.Out;
        Console.SetOut(TextWriter.Null);
        Console.SetError(TextWriter.Null);
    }

    internal static void Stage(string stage) => Pipe.WriteLine($"WORKSHOP_STAGE {stage}");

    internal static void SteamFailure(EResult result)
    {
        var reason = result switch
        {
            EResult.NoConnection or EResult.ConnectFailed => "connection",
            EResult.Timeout => "timeout",
            EResult.ServiceUnavailable or EResult.Busy => "service",
            EResult.RateLimitExceeded or EResult.AccountLoginDeniedThrottle => "rateLimited",
            EResult.InvalidLoginAuthCode or EResult.TwoFactorCodeMismatch => "invalidCode",
            EResult.InvalidPassword => "invalidCredentials",
            EResult.AccessDenied => "accessDenied",
            EResult.FileNotFound => "missing",
            _ => "steamRejected",
        };
        Pipe.WriteLine($"WORKSHOP_ERROR {reason} {(int)result}");
    }

    internal static void Failure(Exception error)
    {
        switch (error)
        {
            case ContentDownloaderException { Message: WorkshopPolicy.Limit or WorkshopPolicy.Blocked or WorkshopPolicy.UnsafeFile }:
                Pipe.WriteLine(error.Message);
                return;
            case AuthenticationException auth:
                SteamFailure(auth.Result);
                return;
            case SteamKitWebRequestException { StatusCode: { } status }:
                Pipe.WriteLine($"WORKSHOP_HTTP {(int)status}");
                return;
            case HttpRequestException { StatusCode: { } http }:
                Pipe.WriteLine($"WORKSHOP_HTTP {(int)http}");
                return;
            default:
                Pipe.WriteLine($"WORKSHOP_ERROR {Reason(error)}");
                return;
        }
    }

    private static string Reason(Exception error)
    {
        return error switch
        {
            TimeoutException or OperationCanceledException => "timeout",
            HttpRequestException { HttpRequestError: HttpRequestError.NameResolutionError } => "dns",
            HttpRequestException { HttpRequestError: HttpRequestError.SecureConnectionError }
                or System.Security.Authentication.AuthenticationException => "tls",
            HttpRequestException or SocketException or SteamKitWebRequestException => "connection",
            MissingMemberException or TypeLoadException or TypeInitializationException
                or PlatformNotSupportedException or System.Reflection.ReflectionTypeLoadException => "runtime",
            InvalidDataException or ProtoBuf.ProtoException or EndOfStreamException => "invalidData",
            IOException or UnauthorizedAccessException => "storage",
            _ => "downloadFailed",
        };
    }
}
