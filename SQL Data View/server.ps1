# SQL Data View - WinCC / Microsoft SQL Server tablolarini tarayicida SALT OKUNUR gosterir.
# Gereksinim: Windows PowerShell 5.1 + .NET Framework 4.5+ (Windows ile birlikte gelir, kurulum gerekmez).
# Calistirma: start.bat  (veya: powershell -ExecutionPolicy Bypass -File server.ps1 -Port 8090)

param(
    [int]$Port = 8090,
    [switch]$NoBrowser
)

$ErrorActionPreference = 'Stop'
$Root       = Split-Path -Parent $MyInvocation.MyCommand.Path
$WebRoot    = Join-Path $Root 'web'
$ConfigPath = Join-Path $Root 'config.json'

Add-Type -AssemblyName System.Data
Add-Type -AssemblyName System.Web.Extensions
Add-Type -AssemblyName System.Security

# ---------------------------------------------------------------------------
# Hizli JSON yazici (buyuk tablolar icin C#; Add-Type .NET icindeki derleyiciyi kullanir)
# ---------------------------------------------------------------------------
Add-Type -ReferencedAssemblies System.Data, System.Xml -TypeDefinition @'
using System;
using System.Text;
using System.Data;
using System.Data.SqlClient;
using System.Diagnostics;
using System.Globalization;

public static class SdvJson
{
    public static string Str(string s)
    {
        var sb = new StringBuilder();
        WriteStr(sb, s);
        return sb.ToString();
    }

    static void WriteStr(StringBuilder sb, string s)
    {
        if (s == null) { sb.Append("null"); return; }
        sb.Append('"');
        foreach (char c in s)
        {
            switch (c)
            {
                case '"': sb.Append("\\\""); break;
                case '\\': sb.Append("\\\\"); break;
                case '\n': sb.Append("\\n"); break;
                case '\r': sb.Append("\\r"); break;
                case '\t': sb.Append("\\t"); break;
                case '<': sb.Append("\\u003c"); break;
                default:
                    if (c < 0x20 || c == (char)0x2028 || c == (char)0x2029)
                        sb.Append("\\u").Append(((int)c).ToString("x4"));
                    else
                        sb.Append(c);
                    break;
            }
        }
        sb.Append('"');
    }

    const long MaxSafeInt = 9007199254740991L;

    static void WriteValue(StringBuilder sb, object v)
    {
        if (v == null || v is DBNull) { sb.Append("null"); return; }
        if (v is string) { WriteStr(sb, (string)v); return; }
        if (v is bool) { sb.Append((bool)v ? "true" : "false"); return; }
        if (v is DateTime) { WriteStr(sb, ((DateTime)v).ToString("yyyy-MM-dd HH:mm:ss.fff", CultureInfo.InvariantCulture)); return; }
        if (v is DateTimeOffset) { WriteStr(sb, ((DateTimeOffset)v).ToString("yyyy-MM-dd HH:mm:ss.fff zzz", CultureInfo.InvariantCulture)); return; }
        if (v is TimeSpan) { WriteStr(sb, ((TimeSpan)v).ToString()); return; }
        if (v is Guid) { WriteStr(sb, v.ToString()); return; }
        if (v is byte[])
        {
            byte[] b = (byte[])v;
            int n = Math.Min(b.Length, 32);
            var h = new StringBuilder("0x");
            for (int i = 0; i < n; i++) h.Append(b[i].ToString("X2"));
            if (b.Length > n) h.Append("... (").Append(b.Length).Append(" bayt)");
            WriteStr(sb, h.ToString());
            return;
        }
        if (v is double || v is float)
        {
            double d = Convert.ToDouble(v, CultureInfo.InvariantCulture);
            if (double.IsNaN(d) || double.IsInfinity(d)) WriteStr(sb, d.ToString(CultureInfo.InvariantCulture));
            else sb.Append(d.ToString("R", CultureInfo.InvariantCulture));
            return;
        }
        if (v is long)
        {
            long l = (long)v;
            if (l > MaxSafeInt || l < -MaxSafeInt) WriteStr(sb, l.ToString(CultureInfo.InvariantCulture));
            else sb.Append(l.ToString(CultureInfo.InvariantCulture));
            return;
        }
        if (v is int || v is short || v is byte || v is sbyte || v is ushort || v is uint)
        {
            sb.Append(Convert.ToString(v, CultureInfo.InvariantCulture));
            return;
        }
        if (v is decimal)
        {
            // decimal'i metin olarak gonder: JavaScript'te hassasiyet kaybolmasin
            WriteStr(sb, ((decimal)v).ToString(CultureInfo.InvariantCulture));
            return;
        }
        WriteStr(sb, Convert.ToString(v, CultureInfo.InvariantCulture));
    }

    // Komutu calistirir, sonucu {"columns":[...],"rows":[[...]],"rowCount":n,"elapsedMs":n} olarak dondurur.
    // PowerShell'in PSObject sarmalayicisini (referans eklemeden, yansima ile) acar
    static object Unwrap(object o)
    {
        while (o != null && o.GetType().FullName == "System.Management.Automation.PSObject")
        {
            object b = o.GetType().GetProperty("BaseObject").GetValue(o, null);
            if (ReferenceEquals(b, o)) break;
            o = b;
        }
        return o;
    }

    // Sozluk / liste / basit degerlerden JSON uretir (ayar dosyasi ve API yanitlari icin)
    public static string Serialize(object o)
    {
        var sb = new StringBuilder();
        WriteAny(sb, o, 0);
        return sb.ToString();
    }

    static void WriteAny(StringBuilder sb, object o, int depth)
    {
        o = Unwrap(o);
        if (depth > 32 || o == null || o is DBNull) { sb.Append("null"); return; }
        if (o is string || o is byte[]) { WriteValue(sb, o); return; }
        var dict = o as System.Collections.IDictionary;
        if (dict != null)
        {
            sb.Append('{');
            bool first = true;
            System.Collections.IDictionaryEnumerator en = dict.GetEnumerator();
            while (en.MoveNext())
            {
                if (!first) sb.Append(',');
                first = false;
                WriteStr(sb, Convert.ToString(Unwrap(en.Key), CultureInfo.InvariantCulture));
                sb.Append(':');
                WriteAny(sb, en.Value, depth + 1);
            }
            sb.Append('}');
            return;
        }
        var list = o as System.Collections.IEnumerable;
        if (list != null)
        {
            sb.Append('[');
            bool first = true;
            foreach (object x in list)
            {
                if (!first) sb.Append(',');
                first = false;
                WriteAny(sb, x, depth + 1);
            }
            sb.Append(']');
            return;
        }
        WriteValue(sb, o);
    }

    public static string Query(SqlCommand cmd)
    {
        var sw = Stopwatch.StartNew();
        var sb = new StringBuilder(4096);
        long count = 0;
        using (SqlDataReader r = cmd.ExecuteReader(CommandBehavior.SingleResult))
        {
            int fc = r.FieldCount;
            sb.Append("{\"columns\":[");
            for (int i = 0; i < fc; i++)
            {
                if (i > 0) sb.Append(',');
                sb.Append("{\"name\":");
                WriteStr(sb, r.GetName(i));
                sb.Append(",\"type\":");
                string tn;
                try { tn = r.GetDataTypeName(i); } catch { tn = "?"; }
                WriteStr(sb, tn);
                sb.Append('}');
            }
            sb.Append("],\"rows\":[");
            while (r.Read())
            {
                if (count > 0) sb.Append(',');
                sb.Append('[');
                for (int i = 0; i < fc; i++)
                {
                    if (i > 0) sb.Append(',');
                    object v;
                    try { v = r.GetValue(i); }
                    catch (Exception)
                    {
                        // or. hierarchyid/geography gibi ek kutuphane isteyen tipler
                        string tn2;
                        try { tn2 = r.GetDataTypeName(i); } catch { tn2 = "?"; }
                        v = "<okunamadi: " + tn2 + ">";
                    }
                    WriteValue(sb, v);
                }
                sb.Append(']');
                count++;
            }
        }
        sw.Stop();
        sb.Append("],\"rowCount\":").Append(count);
        sb.Append(",\"elapsedMs\":").Append(sw.ElapsedMilliseconds);
        sb.Append('}');
        return sb.ToString();
    }
}
'@

$Ser = New-Object System.Web.Script.Serialization.JavaScriptSerializer
$Ser.MaxJsonLength = [int]::MaxValue
$DictType = [System.Collections.Generic.Dictionary[string, object]]

# ---------------------------------------------------------------------------
# Yardimcilar
# ---------------------------------------------------------------------------
function Get-Field($d, [string]$key, $default = $null) {
    if ($null -ne $d -and $d.ContainsKey($key) -and $null -ne $d[$key]) { return $d[$key] }
    return $default
}

function New-Dict { return (New-Object 'System.Collections.Generic.Dictionary[string,object]') }

function Get-InnerMessage($err) {
    $e = $err.Exception
    while ($null -ne $e.InnerException) { $e = $e.InnerException }
    return $e.Message
}

function Quote-Ident([string]$name) { return '[' + $name.Replace(']', ']]') + ']' }

# --- Sifre: Windows DPAPI ile, sadece bu Windows kullanicisinin cozebilecegi sekilde saklanir ---
function Protect-Text([string]$plain) {
    $bytes = [Text.Encoding]::UTF8.GetBytes($plain)
    $enc = [Security.Cryptography.ProtectedData]::Protect($bytes, $null, [Security.Cryptography.DataProtectionScope]::CurrentUser)
    return [Convert]::ToBase64String($enc)
}
function Unprotect-Text([string]$b64) {
    $enc = [Convert]::FromBase64String($b64)
    $bytes = [Security.Cryptography.ProtectedData]::Unprotect($enc, $null, [Security.Cryptography.DataProtectionScope]::CurrentUser)
    return [Text.Encoding]::UTF8.GetString($bytes)
}

# --- Ayar dosyasi ---
function Load-Config {
    $cfg = $null
    if (Test-Path -LiteralPath $ConfigPath) {
        $txt = [IO.File]::ReadAllText($ConfigPath, [Text.Encoding]::UTF8)
        if ($txt.Trim().Length -gt 0) { $cfg = $Ser.Deserialize($txt, $DictType) }
    }
    if ($null -eq $cfg) { $cfg = New-Dict }
    if (-not $cfg.ContainsKey('connections') -or $null -eq $cfg['connections']) {
        $cfg['connections'] = New-Object System.Collections.ArrayList
    }
    elseif (-not ($cfg['connections'] -is [System.Collections.ArrayList])) {
        $cfg['connections'] = New-Object System.Collections.ArrayList (, @($cfg['connections']))
    }
    return $cfg
}

function Save-Config($cfg) {
    $json = [SdvJson]::Serialize($cfg)
    $tmp = $ConfigPath + '.tmp'
    [IO.File]::WriteAllText($tmp, $json, (New-Object Text.UTF8Encoding($false)))
    Move-Item -LiteralPath $tmp -Destination $ConfigPath -Force
}

function Find-Connection($cfg, [string]$name) {
    foreach ($c in $cfg['connections']) {
        if ([string]::Equals([string](Get-Field $c 'name' ''), $name, [StringComparison]::OrdinalIgnoreCase)) { return $c }
    }
    return $null
}

function Get-PublicConnections($cfg) {
    $list = New-Object System.Collections.ArrayList
    foreach ($c in $cfg['connections']) {
        $p = New-Dict
        foreach ($k in $c.Keys) { if ($k -ne 'passwordEnc') { $p[$k] = $c[$k] } }
        $p['hasPassword'] = [bool](Get-Field $c 'passwordEnc' '')
        [void]$list.Add($p)
    }
    $out = New-Dict
    $out['connections'] = $list
    $out['last'] = Get-Field $cfg 'last' ''
    return [SdvJson]::Serialize($out)
}

# --- SQL baglantisi (her istekte yeni, havuzsuz; ApplicationIntent=ReadOnly) ---
function Open-Sql($conn, [string]$database) {
    $server = [string](Get-Field $conn 'server' '')
    if (-not $server.Trim()) { throw 'Sunucu adi bos olamaz (ornek: .\WINCC veya PCADI\WINCC).' }

    $b = New-Object System.Data.SqlClient.SqlConnectionStringBuilder
    # Not: PowerShell bu nesnede $b.Ozellik = ... atamasini sozluk anahtari sanir;
    # bu yuzden SQL'in gercek anahtar adlari indeksleyiciyle verilir.
    $b['Data Source'] = $server.Trim()
    if ($database) { $b['Initial Catalog'] = [string]$database }
    $b['Application Name'] = 'SQL Data View (salt okunur)'
    $b['ApplicationIntent'] = 'ReadOnly'
    $b['Connect Timeout'] = [int](Get-Field $conn 'connectTimeout' 15)
    $b['TrustServerCertificate'] = $true
    $b['Pooling'] = $false

    if ((Get-Field $conn 'auth' 'windows') -eq 'sql') {
        $b['Integrated Security'] = $false
        $b['User ID'] = [string](Get-Field $conn 'user' '')
        $pw = [string](Get-Field $conn 'password' '')
        if (-not $pw) {
            $saved = Find-Connection (Load-Config) ([string](Get-Field $conn 'name' ''))
            $enc = [string](Get-Field $saved 'passwordEnc' '')
            if ($enc) { $pw = Unprotect-Text $enc }
        }
        $b['Password'] = [string]$pw
    }
    else {
        $b['Integrated Security'] = $true
    }

    $sql = New-Object System.Data.SqlClient.SqlConnection ($b.ToString())
    $sql.Open()

    # Okumalar WinCC runtime'inin yazdigi tablolari kilitlemesin
    $cmd = $sql.CreateCommand()
    $cmd.CommandText = 'SET TRANSACTION ISOLATION LEVEL READ UNCOMMITTED; SET LOCK_TIMEOUT 5000;'
    [void]$cmd.ExecuteNonQuery()
    return $sql
}

function Invoke-Query($sql, [string]$text, $params = @{}, [int]$timeout = 30) {
    $cmd = $sql.CreateCommand()
    $cmd.CommandText = $text
    $cmd.CommandTimeout = $timeout
    foreach ($k in $params.Keys) { [void]$cmd.Parameters.AddWithValue($k, $params[$k]) }
    return [SdvJson]::Query($cmd)
}

# ---------------------------------------------------------------------------
# API islemleri (yalnizca SELECT; kullanicidan serbest SQL alinmaz)
# ---------------------------------------------------------------------------
function Api-Test($body) {
    $sql = Open-Sql (Get-Field $body 'conn' (New-Dict)) ''
    try {
        return Invoke-Query $sql "SELECT @@SERVERNAME AS [server], SUSER_SNAME() AS [login], CAST(SERVERPROPERTY('ProductVersion') AS nvarchar(64)) AS [version], CAST(SERVERPROPERTY('Edition') AS nvarchar(128)) AS [edition]"
    } finally { $sql.Dispose() }
}

function Api-Databases($body) {
    $sql = Open-Sql (Get-Field $body 'conn' (New-Dict)) ''
    try {
        return Invoke-Query $sql 'SELECT name, database_id, create_date FROM sys.databases WHERE state = 0 AND HAS_DBACCESS(name) = 1 ORDER BY name'
    } finally { $sql.Dispose() }
}

function Api-Tables($body) {
    $db = [string](Get-Field $body 'database' '')
    if (-not $db) { throw 'Veritabani secilmedi.' }
    $sql = Open-Sql (Get-Field $body 'conn' (New-Dict)) $db
    try {
        $q = @"
SELECT s.name AS [schema], o.name AS [name],
       CASE o.type WHEN 'U' THEN 'tablo' ELSE 'view' END AS [type],
       (SELECT SUM(p.rows) FROM sys.partitions p WHERE p.object_id = o.object_id AND p.index_id IN (0,1)) AS [rows]
FROM sys.objects o
JOIN sys.schemas s ON s.schema_id = o.schema_id
WHERE o.type IN ('U','V') AND o.is_ms_shipped = 0
ORDER BY s.name, o.name
"@
        return Invoke-Query $sql $q
    } finally { $sql.Dispose() }
}

function Api-Read($body) {
    $db     = [string](Get-Field $body 'database' '')
    $schema = [string](Get-Field $body 'schema' '')
    $table  = [string](Get-Field $body 'table' '')
    if (-not $db -or -not $schema -or -not $table) { throw 'Veritabani / sema / tablo eksik.' }
    $timeout = [int](Get-Field (Get-Field $body 'conn' (New-Dict)) 'queryTimeout' 120)

    $sql = Open-Sql (Get-Field $body 'conn' (New-Dict)) $db
    try {
        # Tablonun gercekten var oldugunu parametreli sorguyla dogrula
        $chk = $sql.CreateCommand()
        $chk.CommandText = "SELECT COUNT(*) FROM sys.objects o JOIN sys.schemas s ON s.schema_id = o.schema_id WHERE o.type IN ('U','V') AND s.name = @s AND o.name = @t"
        [void]$chk.Parameters.AddWithValue('@s', $schema)
        [void]$chk.Parameters.AddWithValue('@t', $table)
        if ([int]$chk.ExecuteScalar() -ne 1) { throw "Tablo bulunamadi: $schema.$table" }

        $text = 'SELECT * FROM ' + (Quote-Ident $schema) + '.' + (Quote-Ident $table)
        return Invoke-Query $sql $text @{} $timeout
    } finally { $sql.Dispose() }
}

function Api-SaveConnection($body) {
    $name = ([string](Get-Field $body 'name' '')).Trim()
    if (-not $name) { throw 'Baglanti adi bos olamaz.' }

    $cfg = Load-Config
    $old = Find-Connection $cfg $name

    $c = New-Dict
    foreach ($k in $body.Keys) {
        if ($k -ne 'password' -and $k -ne 'passwordEnc' -and $k -ne 'hasPassword') { $c[$k] = $body[$k] }
    }
    $c['name'] = $name

    if ((Get-Field $c 'auth' 'windows') -eq 'sql') {
        $pw = [string](Get-Field $body 'password' '')
        if ($pw) { $c['passwordEnc'] = Protect-Text $pw }
        elseif ($null -ne $old -and (Get-Field $old 'passwordEnc' '')) { $c['passwordEnc'] = $old['passwordEnc'] }
    }

    if ($null -ne $old) {
        $idx = $cfg['connections'].IndexOf($old)
        $cfg['connections'][$idx] = $c
    } else {
        [void]$cfg['connections'].Add($c)
    }
    $cfg['last'] = $name
    Save-Config $cfg
    return Get-PublicConnections $cfg
}

function Api-DeleteConnection($body) {
    $cfg = Load-Config
    $old = Find-Connection $cfg ([string](Get-Field $body 'name' ''))
    if ($null -ne $old) { $cfg['connections'].Remove($old) }
    if ((Get-Field $cfg 'last' '') -eq (Get-Field $body 'name' '')) { $cfg['last'] = '' }
    Save-Config $cfg
    return Get-PublicConnections $cfg
}

# ---------------------------------------------------------------------------
# HTTP
# ---------------------------------------------------------------------------
$StaticFiles = @{
    '/'           = @('index.html', 'text/html; charset=utf-8')
    '/index.html' = @('index.html', 'text/html; charset=utf-8')
    '/app.js'     = @('app.js',     'application/javascript; charset=utf-8')
    '/style.css'  = @('style.css',  'text/css; charset=utf-8')
}

function Send-Bytes($ctx, [int]$status, [string]$ctype, [byte[]]$bytes) {
    $res = $ctx.Response
    $res.StatusCode = $status
    $res.ContentType = $ctype
    $res.Headers['Cache-Control'] = 'no-store'
    $res.Headers['X-Content-Type-Options'] = 'nosniff'
    $res.ContentLength64 = $bytes.Length
    $res.OutputStream.Write($bytes, 0, $bytes.Length)
    $res.OutputStream.Close()
}

function Send-Json($ctx, [string]$json, [int]$status = 200) {
    Send-Bytes $ctx $status 'application/json; charset=utf-8' ([Text.Encoding]::UTF8.GetBytes($json))
}

function Handle-Request($ctx) {
    $req  = $ctx.Request
    $path = $req.Url.AbsolutePath

    if ($req.HttpMethod -eq 'GET' -and $StaticFiles.ContainsKey($path)) {
        $f = $StaticFiles[$path]
        Send-Bytes $ctx 200 $f[1] ([IO.File]::ReadAllBytes((Join-Path $WebRoot $f[0])))
        return
    }

    if (-not $path.StartsWith('/api/')) { Send-Json $ctx '{"error":"Bulunamadi"}' 404; return }

    # Baska web sitelerinin bu yerel API'yi cagirmasini engelle (ozel baslik = CORS on-kontrolu, izin verilmez)
    if ($req.Headers['X-SDV'] -ne '1') { Send-Json $ctx '{"error":"Yasak"}' 403; return }

    $body = New-Dict
    if ($req.HttpMethod -eq 'POST') {
        $reader = New-Object IO.StreamReader($req.InputStream, [Text.Encoding]::UTF8)
        $txt = $reader.ReadToEnd()
        $reader.Dispose()
        if ($txt.Trim()) { $body = $Ser.Deserialize($txt, $DictType) }
    }

    $key = $req.HttpMethod + ' ' + $path
    switch ($key) {
        'GET /api/connections'         { Send-Json $ctx (Get-PublicConnections (Load-Config)) }
        'POST /api/connections'        { Send-Json $ctx (Api-SaveConnection $body) }
        'POST /api/connections/delete' { Send-Json $ctx (Api-DeleteConnection $body) }
        'POST /api/test'               { Send-Json $ctx (Api-Test $body) }
        'POST /api/databases'          { Send-Json $ctx (Api-Databases $body) }
        'POST /api/tables'             { Send-Json $ctx (Api-Tables $body) }
        'POST /api/read'               { Send-Json $ctx (Api-Read $body) }
        default                        { Send-Json $ctx '{"error":"Bilinmeyen istek"}' 404 }
    }
}

$listener = New-Object System.Net.HttpListener
$listener.Prefixes.Add("http://localhost:$Port/")
try {
    $listener.Start()
} catch {
    Write-Host "Port $Port acilamadi: $(Get-InnerMessage $_)" -ForegroundColor Red
    Write-Host "Baska bir port deneyin: powershell -ExecutionPolicy Bypass -File server.ps1 -Port 8091"
    exit 1
}

$url = "http://localhost:$Port/"
Write-Host ''
Write-Host '  SQL Data View calisiyor (salt okunur)' -ForegroundColor Green
Write-Host "  Adres : $url"
Write-Host '  Durdurmak icin bu pencerede Ctrl+C veya pencereyi kapatin.'
Write-Host ''
if (-not $NoBrowser) { Start-Process $url }

try {
    while ($listener.IsListening) {
        $ar = $listener.BeginGetContext($null, $null)
        while (-not $ar.AsyncWaitHandle.WaitOne(300)) { }
        $ctx = $listener.EndGetContext($ar)
        $started = Get-Date
        try {
            Handle-Request $ctx
        } catch {
            $msg = Get-InnerMessage $_
            Write-Host ("[{0:HH:mm:ss}] HATA {1}: {2}" -f $started, $ctx.Request.Url.AbsolutePath, $msg) -ForegroundColor Yellow
            try { Send-Json $ctx ('{"error":' + [SdvJson]::Str($msg) + '}') 500 } catch { }
        }
    }
} finally {
    $listener.Stop()
    $listener.Close()
}
