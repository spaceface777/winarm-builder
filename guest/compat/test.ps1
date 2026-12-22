$ErrorActionPreference = 'Stop'
$reportDir = Join-Path $env:ProgramData 'WinArm\runtime'
New-Item -ItemType Directory -Path $reportDir -Force | Out-Null
$report = Join-Path $reportDir 'compat.json'
$results = @()
$machines = [ordered]@{ arm64=0xaa64; x86=0x014c; x64=0x8664 }
foreach ($arch in $machines.Keys) {
    $exe = Join-Path $PSScriptRoot "$arch.exe"
    $entry = [ordered]@{ architecture=$arch; expectedMachine=$machines[$arch]; machine=$null; sha256=$null; exitCode=$null; passed=$false; error=$null; stdout=$null; stderr=$null }
    try {
        $data = [IO.File]::ReadAllBytes($exe)
        if ($data.Length -lt 64 -or [BitConverter]::ToUInt16($data,0) -ne 0x5a4d) { throw 'Invalid DOS header' }
        $pe = [BitConverter]::ToInt32($data,60)
        if ($pe -lt 0 -or $pe -gt ($data.Length-6) -or [BitConverter]::ToUInt32($data,$pe) -ne 0x4550) { throw 'Invalid PE header' }
        $entry.machine = [BitConverter]::ToUInt16($data,$pe+4)
        if ($entry.machine -ne $entry.expectedMachine) { throw 'Unexpected PE architecture' }
        $entry.sha256 = (Get-FileHash -Algorithm SHA256 -LiteralPath $exe).Hash
        $p = New-Object System.Diagnostics.Process
        try {
            $p.StartInfo.FileName = $exe
            $p.StartInfo.UseShellExecute = $false
            $p.StartInfo.CreateNoWindow = $true
            $p.StartInfo.RedirectStandardOutput = $true
            $p.StartInfo.RedirectStandardError = $true
            if (-not $p.Start()) { throw 'Process did not start' }
            $outTask = $p.StandardOutput.ReadToEndAsync()
            $errTask = $p.StandardError.ReadToEndAsync()
            if (-not $p.WaitForExit(30000)) {
                $p.Kill()
                $p.WaitForExit()
                throw 'Timed out after 30 seconds'
            }
            $entry.exitCode = [int]$p.ExitCode
            $entry.stdout = [string]($outTask.GetAwaiter().GetResult())
            $entry.stderr = [string]($errTask.GetAwaiter().GetResult())
        } finally { $p.Dispose() }
        $expectedLabel = if ($arch -eq 'arm64') { 'ARM64' } else { $arch }
        $entry.passed = ($entry.exitCode -eq 42 -and $entry.stdout.Trim() -ceq "$expectedLabel Win32 execution OK")
        if (-not $entry.passed) { throw "Unexpected result: exit $($entry.exitCode)" }
    } catch { $entry.error = $_.Exception.Message }
    $results += [pscustomobject]$entry
}
$summary = [ordered]@{ timestamp=(Get-Date -Format o); hostArchitecture=$env:PROCESSOR_ARCHITECTURE; results=$results; passed=(@($results | Where-Object { -not $_.passed }).Count -eq 0) }
$json = $summary | ConvertTo-Json -Depth 5
Set-Content -LiteralPath $report -Value $json -Encoding UTF8
$json
if (-not $summary.passed) { exit 1 }
exit 0
