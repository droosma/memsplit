# Reads or sets the RTX Spark GPU memory size in the UEFI firmware. Called by `memsplit` in Ubuntu.
# This is the same variable the slider in the NVIDIA app writes. Layout documented by NVIDIA:
#   https://github.com/NVIDIA/nvidia-linux-utils/tree/main/nvidia-display-carveout
# Needs administrator rights. The new size applies at the next boot.
param(
    [Parameter(Mandatory)][ValidateSet('get', 'set', 'selftest')][string]$Action,
    [int]$SizeMiB = 0,
    [string]$ResultFile
)
$ErrorActionPreference = 'Stop'
$Guid = '{4b086294-0740-4f71-a7b5-85a329c7ec5f}'
$MiB = 1MB

Add-Type -TypeDefinition @'
using System;
using System.ComponentModel;
using System.Runtime.InteropServices;
public static class Fw {
    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    static extern uint GetFirmwareEnvironmentVariableExW(string name, string guid, byte[] buf, uint size, out uint attrs);
    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    static extern bool SetFirmwareEnvironmentVariableExW(string name, string guid, byte[] buf, uint size, uint attrs);
    [DllImport("kernel32.dll")] static extern IntPtr GetCurrentProcess();
    [DllImport("kernel32.dll")] static extern bool CloseHandle(IntPtr h);
    [DllImport("advapi32.dll", SetLastError = true)]
    static extern bool OpenProcessToken(IntPtr proc, uint access, out IntPtr token);
    [DllImport("advapi32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    static extern bool LookupPrivilegeValueW(string system, string name, out long luid);
    [StructLayout(LayoutKind.Sequential, Pack = 4)]
    struct TokPriv { public uint Count; public long Luid; public uint Attr; }
    [DllImport("advapi32.dll", SetLastError = true)]
    static extern bool AdjustTokenPrivileges(IntPtr token, bool disableAll, ref TokPriv state, uint len, IntPtr prev, IntPtr retLen);

    public static void EnablePrivilege() {
        IntPtr token;
        if (!OpenProcessToken(GetCurrentProcess(), 0x28, out token)) throw new Win32Exception();
        try {
            TokPriv tp = new TokPriv(); tp.Count = 1; tp.Attr = 2;
            if (!LookupPrivilegeValueW(null, "SeSystemEnvironmentPrivilege", out tp.Luid)) throw new Win32Exception();
            bool ok = AdjustTokenPrivileges(token, false, ref tp, 0, IntPtr.Zero, IntPtr.Zero);
            int err = Marshal.GetLastWin32Error();
            if (!ok || err != 0) throw new Win32Exception(err);
        } finally { CloseHandle(token); }
    }
    public static byte[] Read(string name, string guid, out uint attrs) {
        byte[] buf = new byte[1024];
        uint n = GetFirmwareEnvironmentVariableExW(name, guid, buf, (uint)buf.Length, out attrs);
        if (n == 0) throw new Win32Exception();
        byte[] data = new byte[n]; Array.Copy(buf, data, n); return data;
    }
    public static void Write(string name, string guid, byte[] data, uint attrs) {
        if (!SetFirmwareEnvironmentVariableExW(name, guid, data, (uint)data.Length, attrs)) throw new Win32Exception();
    }
}
'@

function U32($b, $o) { [BitConverter]::ToUInt32($b, $o) }
function U64($b, $o) { [BitConverter]::ToUInt64($b, $o) }

function Assert-Versioned($b, $min, $name) {
    if ($b.Length -lt $min -or ((U32 $b 0) -shr 16) -ne 2 -or (U32 $b 4) -lt $min -or (U32 $b 4) -gt $b.Length) {
        throw "$name has a layout this script does not know. Nothing was changed."
    }
}

# Pure: checks the raw variables and returns their meaning.
function ConvertFrom-Raw([byte[]]$pref, [byte[]]$policy, [byte[]]$status) {
    if ($pref.Length -ne 21 -or $pref[20] -gt 1) { throw 'EXPOSED_DISP_FRM has a layout this script does not know. Nothing was changed.' }
    Assert-Versioned $policy 40 'DISP_FRM_POLICY'
    Assert-Versioned $status 24 'DISP_FRM_STATUS'
    $r = [ordered]@{
        storedMiB  = [int](U32 $pref 0)
        explicit   = [bool]$pref[20]
        appliedMiB = [int]((U64 $status 8) / $MiB)
        statusCode = [int](U64 $status 16)
        minMiB     = [int]((U64 $policy 8) / $MiB)
        maxMiB     = [int]((U64 $policy 16) / $MiB)
        defaultMiB = [int]((U64 $policy 24) / $MiB)
        stepMiB    = [int]((U64 $policy 32) / $MiB)
    }
    if ($r.stepMiB -le 0 -or $r.minMiB -le 0 -or $r.minMiB -gt $r.maxMiB) { throw 'DISP_FRM_POLICY contains invalid limits. Nothing was changed.' }
    $r
}

# Pure: the same record with only the size and the "set explicitly" flag replaced.
function New-Pref([byte[]]$pref, $info, [int]$size) {
    if ($size -lt $info.minMiB -or $size -gt $info.maxMiB) { throw "$size MiB is outside the firmware limits ($($info.minMiB) to $($info.maxMiB) MiB)." }
    if ($size % $info.stepMiB) { throw "$size MiB is not a multiple of $($info.stepMiB) MiB." }
    $new = [byte[]]$pref.Clone()
    [BitConverter]::GetBytes([uint32]$size).CopyTo($new, 0)
    $new[20] = 1
    , $new
}

function Invoke-Selftest {
    $b = { param($vals) $o = @(); foreach ($v in $vals) { $o += [BitConverter]::GetBytes($v) }; , [byte[]]$o }
    $pref = [byte[]]((& $b @([uint32]65536, [uint64](512 * $MiB), [uint64](4096 * $MiB))) + [byte]1)
    $policy = & $b @([uint32]0x20000, [uint32]40, [uint64](4096 * $MiB), [uint64](98304 * $MiB), [uint64](64000 * $MiB), [uint64](512 * $MiB))
    $status = & $b @([uint32]0x20000, [uint32]24, [uint64](65536 * $MiB), [uint64]1)
    $i = ConvertFrom-Raw $pref $policy $status
    if ("$($i.Values)" -ne '65536 True 65536 1 4096 98304 64000 512') { throw "decode: $($i.Values)" }
    $n = New-Pref $pref $i 49152
    if ((U32 $n 0) -ne 49152 -or $n.Length -ne 21 -or (Compare-Object $n[4..20] $pref[4..20] -SyncWindow 0)) { throw 'encode' }
    foreach ($bad in 2048, 98816, 50000) {
        $threw = $false; try { New-Pref $pref $i $bad | Out-Null } catch { $threw = $true }
        if (-not $threw) { throw "accepted $bad" }
    }
    $threw = $false; try { ConvertFrom-Raw $pref[0..19] $policy $status | Out-Null } catch { $threw = $true }
    if (-not $threw) { throw 'accepted short record' }
    [ordered]@{ selftest = 'ok' }
}

try {
    if ($Action -eq 'selftest') { $result = Invoke-Selftest }
    else {
        [Fw]::EnablePrivilege()
        $attrs = [uint32]0; $x = [uint32]0
        $pref = [Fw]::Read('EXPOSED_DISP_FRM', $Guid, [ref]$attrs)
        $policy = [Fw]::Read('DISP_FRM_POLICY', $Guid, [ref]$x)
        $status = [Fw]::Read('DISP_FRM_STATUS', $Guid, [ref]$x)
        $result = ConvertFrom-Raw $pref $policy $status
        if ($Action -eq 'set' -and -not ($result.storedMiB -eq $SizeMiB -and $result.explicit)) {
            $new = New-Pref $pref $result $SizeMiB
            try {
                [Fw]::Write('EXPOSED_DISP_FRM', $Guid, $new, $attrs)
                $back = [Fw]::Read('EXPOSED_DISP_FRM', $Guid, [ref]$x)
                if ([BitConverter]::ToString($back) -ne [BitConverter]::ToString($new)) { throw 'The firmware did not keep the new value.' }
            } catch {
                $why = $_.Exception.Message
                try { [Fw]::Write('EXPOSED_DISP_FRM', $Guid, $pref, $attrs) }
                catch { throw "$why Putting the old value back failed too: check the slider in the NVIDIA app before you reboot." }
                throw "$why The old value was put back."
            }
            $result.storedMiB = $SizeMiB; $result.explicit = $true
        }
    }
    $code = 0
} catch {
    $result = [ordered]@{ error = $_.Exception.Message }
    $code = 1
}
$json = $result | ConvertTo-Json -Compress
if ($ResultFile) { [IO.File]::WriteAllText($ResultFile, $json) } else { $json }
exit $code
