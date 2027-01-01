# Runs the tests in the zip make-windows-arm64-tests.ps1 makes, and packs the
# results into a zip on the Desktop, to send back. Started by run-tests.cmd.
# Sample windows open and close on their own during the run.
#
# Every test is its own process with a time limit, so a crash or a hang
# doesn't stop the rest.

$ErrorActionPreference = 'Stop'
$timeoutSeconds = 600

$root = $PSScriptRoot
$commit = (Get-Content "$root\commit.txt").Trim()
$name = "slag-windows-arm64-results-$(Get-Date -Format yyyy-MM-dd)-$commit"
$results = "$root\results\$name"
if (Test-Path $results) { Remove-Item -Recurse -Force $results }
New-Item -ItemType Directory -Force $results | Out-Null
$started = Get-Date

# Runs a program from its own folder, where it finds its files. Returns the
# exit code (null: timed out) and its output.
function Invoke-Test([string]$program, [string]$arguments) {
    $info = New-Object System.Diagnostics.ProcessStartInfo
    $info.FileName = $program
    $info.Arguments = $arguments
    $info.WorkingDirectory = Split-Path -Parent $program
    $info.UseShellExecute = $false
    $info.RedirectStandardOutput = $true
    $info.RedirectStandardError = $true
    $process = [System.Diagnostics.Process]::Start($info)
    $output = $process.StandardOutput.ReadToEndAsync()
    $errors = $process.StandardError.ReadToEndAsync()
    $code = $null
    if ($process.WaitForExit($timeoutSeconds * 1000)) {
        $code = $process.ExitCode
    }
    else {
        $process.Kill()
        $process.WaitForExit()
    }
    return @{ Code = $code; Output = $output.Result + $errors.Result }
}

# No computer or user name: the results may leave the machine.
$os = Get-CimInstance Win32_OperatingSystem
$system = @(
    "commit: $commit",
    "date: $(Get-Date -Format 'yyyy-MM-dd HH:mm')",
    "windows: $($os.Caption) $($os.Version)",
    "processor: $((Get-CimInstance Win32_Processor | Select-Object -First 1).Name) ($env:PROCESSOR_ARCHITECTURE)",
    "memory: $([math]::Round($os.TotalVisibleMemorySize / 1MB)) GB")
foreach ($gpu in Get-CimInstance Win32_VideoController) {
    $date = if ($gpu.DriverDate) { $gpu.DriverDate.ToString('yyyy-MM-dd') } else { 'no date' }
    $system += "gpu: $($gpu.Name), driver $($gpu.DriverVersion) ($date)"
}
$system | Set-Content -Encoding utf8 "$results\system.txt"

$summary = @()
foreach ($preset in 'debug', 'release') {
    $tests = @()
    foreach ($program in 'unit\slag_unit_tests', 'validation\slag_validation_tests', 'backend\slag_backend_tests') {
        $path = "$root\$preset\$program.exe"
        $list = Invoke-Test $path '--list-test-cases --no-intro'
        $names = @($list.Output -split "`r?`n" | Where-Object { $_ -and $_ -notmatch '^(\[doctest\]|===)' })
        if ($list.Code -ne 0 -or $names.Count -eq 0) {
            $tests += @{ Name = "$program (listing its tests)"; Program = $path; Arguments = '--list-test-cases' }
        }
        foreach ($test in $names) {
            # Commas separate filters, and quotes end the argument.
            $filter = $test.Replace('\', '\\').Replace(',', '\,').Replace('"', '\"')
            $tests += @{ Name = $test; Program = $path; Arguments = "--test-case=`"$filter`" --no-intro" }
        }
    }
    $tests += @{ Name = 'header_check'; Program = "$root\$preset\unit\slag_header_check.exe"; Arguments = '' }
    foreach ($sample in Get-ChildItem "$root\$preset\samples\*.exe") {
        $tests += @{ Name = "sample_$($sample.BaseName)"; Program = $sample.FullName; Arguments = '--backend d3d12 --frames 120' }
    }

    $failed = @()
    $log = New-Object System.Text.StringBuilder
    $index = 0
    foreach ($test in $tests) {
        ++$index
        $clock = [System.Diagnostics.Stopwatch]::StartNew()
        try { $run = Invoke-Test $test.Program $test.Arguments }
        catch { $run = @{ Code = -1; Output = "couldn't start: $($_.Exception.InnerException.Message)" } }
        # A filter that matches nothing would pass without running anything.
        $ran = $test.Arguments -notmatch '^--test-case=' -or $run.Output -notmatch 'test cases:\s+0 '
        if ($run.Code -eq 0 -and $ran) { $state = 'passed' }
        elseif ($null -eq $run.Code) { $state = 'TIMED OUT' }
        elseif (-not $ran) { $state = 'NOT RUN' }
        else { $state = 'FAILED (exit 0x{0:X8})' -f $run.Code }
        if ($state -ne 'passed') { $failed += "  $($test.Name): $state" }
        $line = '{0} {1}/{2} {3}: {4} ({5:N1} s)' -f $preset, $index, $tests.Count, $test.Name, $state, $clock.Elapsed.TotalSeconds
        Write-Host $line
        [void]$log.AppendLine("=== $line").AppendLine($run.Output)
    }
    $log.ToString() | Set-Content -Encoding utf8 "$results\$preset-tests.log"
    $summary += "${preset}: $($tests.Count - $failed.Count) of $($tests.Count) tests passed"
    $summary += $failed

    # Images from failed image checks (tests/backend/ImageCheck.h).
    foreach ($image in Get-ChildItem "$root\$preset\backend\golden\*.actual.rgba" | Where-Object LastWriteTime -GE $started) {
        New-Item -ItemType Directory -Force "$results\images" | Out-Null
        Copy-Item $image.FullName "$results\images\$preset-$($image.Name)"
    }
}
$summary | Set-Content -Encoding utf8 "$results\summary.txt"

$zip = "$([Environment]::GetFolderPath('Desktop'))\$name.zip"
if (Test-Path $zip) { Remove-Item $zip }
Compress-Archive -Path $results -DestinationPath $zip
Write-Host ''
$summary | ForEach-Object { Write-Host $_ }
Write-Host ''
Write-Host "Please send this file back: $zip"
