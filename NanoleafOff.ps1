<#
Turns a Nanoleaf device on at startup/sign-in and off at shutdown/restart.

Easiest: double-click NanoleafControl.bat (it opens a menu with all of the below).
Command line: only -Install and -Uninstall need an Administrator PowerShell window.
  Install:     powershell -ExecutionPolicy Bypass -File .\NanoleafOff.ps1 -Install -Ip 192.168.0.78
  Check/test:   powershell -ExecutionPolicy Bypass -File .\NanoleafOff.ps1 -Test
  New token:    powershell -ExecutionPolicy Bypass -File .\NanoleafOff.ps1 -NewToken
  Uninstall:    powershell -ExecutionPolicy Bypass -File .\NanoleafOff.ps1 -Uninstall

-Test       Checks the saved token. If it works, flips the lights, confirms the change, and restores them.
            Exit codes: 0 = all good, 2 = token rejected, 3 = unreachable, 4 = control test failed.
-NewToken   Gets a fresh token and saves it. Put the Nanoleaf in pairing mode first
            (hold the controller's power button 5-7 seconds until the LED flashes).
            Add -Ip to switch to a different IP address.
-CheckTasks Shows whether the two scheduled tasks exist, their last run time and result
            (run it as Administrator: standard users cannot see these tasks).
-Menu       Shows the menu (what NanoleafControl.bat runs).
-Pause      Waits for Enter before closing (used for the elevated install window).
No switches turns the lights off; -On turns them on (this is what the scheduled tasks run).

Log: C:\ProgramData\NanoleafOff\nanoleaf.log
Every run writes a start line, each request sent, each response received (status, timing, body)
and an end line with the exit code. All lines of one run share a run ID in [brackets].
Your token is never written in full: only its last 4 characters appear.
#>
param(
    [switch]$Install,
    [switch]$Uninstall,
    [switch]$Test,
    [switch]$NewToken,
    [switch]$On,
    [switch]$Menu,
    [switch]$CheckTasks,
    [switch]$Pause,
    [string]$Ip
)

$ErrorActionPreference = 'Stop'
$ScriptVersion = '4'
$RunId      = [guid]::NewGuid().ToString('N').Substring(0, 8)
$TaskName   = 'Nanoleaf Off on Shutdown'
$OnTaskName = 'Nanoleaf On at Startup'
$InstallDir = Join-Path $env:ProgramFiles 'NanoleafOff'
$ScriptPath = Join-Path $InstallDir 'NanoleafOff.ps1'
$LogDir     = Join-Path $env:ProgramData 'NanoleafOff'   # also holds the settings, so changing them needs no admin
$ConfigPath = Join-Path $LogDir 'config.json'
$LegacyConfigPath = Join-Path $InstallDir 'config.json'  # where earlier versions kept the settings
$LogPath    = Join-Path $LogDir 'nanoleaf.log'
# Show request/response detail on screen when a person runs the script (scheduled runs are not interactive)
$Echo = $Install -or $Test -or $NewToken -or [Environment]::UserInteractive
$script:KnownToken = $null
$script:LogWarned  = $false

# ---------- Logging ----------
function Write-Log([string]$Message, [string]$Level = 'INFO') {
    # Screen: INFO/WARN/ERROR always; TRACE (requests/responses) only when run by hand
    if ($Level -ne 'TRACE') {
        $color = switch ($Level) { 'ERROR' { 'Red' } 'WARN' { 'Yellow' } default { 'White' } }
        Write-Host $Message -ForegroundColor $color
    } elseif ($Echo) {
        Write-Host "  $Message" -ForegroundColor DarkGray
    }
    # File: everything
    try {
        if (-not (Test-Path $LogDir)) { New-Item -ItemType Directory -Path $LogDir -Force | Out-Null }
        if ((Test-Path $LogPath) -and ((Get-Item $LogPath).Length -gt 1MB)) { Move-Item $LogPath "$LogPath.old" -Force }
        $line = '{0:yyyy-MM-dd HH:mm:ss.fff}  {1}  [{2}]  {3}' -f (Get-Date), $Level.PadRight(5), $RunId, ($Message -replace '\r?\n', ' | ')
        Add-Content -Path $LogPath -Value $line
    } catch {
        if (-not $script:LogWarned) {
            $script:LogWarned = $true
            Write-Host "(Could not write to the log file $LogPath : $($_.Exception.Message))" -ForegroundColor Yellow
        }
    }
}

function Hide-Secrets([string]$Text) {
    if (-not $Text) { return $Text }
    $t = $Text -replace '("auth_token"\s*:\s*")[^"]+(")', '$1****$2'
    if ($script:KnownToken -and $script:KnownToken.Length -gt 4) {
        $t = $t.Replace($script:KnownToken, '****' + $script:KnownToken.Substring($script:KnownToken.Length - 4))
    }
    return $t
}

function Format-Body([string]$Text) {
    if (-not $Text) { return '(empty)' }
    $t = (Hide-Secrets $Text) -replace '\s+', ' '
    if ($t.Length -gt 400) { return $t.Substring(0, 400) + "... ($($Text.Length) chars total)" }
    return $t
}

function Exit-Run([int]$Code) {
    Write-Log "RUN END exit code $Code" 'TRACE'
    if ($Pause) { Read-Host 'Press Enter to close this window' | Out-Null }
    exit $Code
}

trap {
    Write-Log "UNHANDLED ERROR: $($_.Exception.Message) (line $($_.InvocationInfo.ScriptLineNumber))" 'ERROR'
    Write-Log "RUN END exit code 1" 'TRACE'
    if ($Pause) { Read-Host 'Press Enter to close this window' | Out-Null }
    exit 1
}

# ---------- Helpers ----------
function Test-IsAdmin {
    ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole(
        [Security.Principal.WindowsBuiltInRole]::Administrator)
}

function Get-HttpStatus($ErrorRecord) {
    # HTTP status code of a failed web request, or $null if there was no response (network problem)
    $response = $ErrorRecord.Exception.Response
    if ($response) { return [int]$response.StatusCode }
    return $null
}

function Invoke-Nanoleaf {
    # One place that sends every request to the device, so every request and response is logged.
    # Returns an object with Status and Body (parsed JSON, or $null). Throws on failure.
    param(
        [string]$DeviceIp,
        [string]$Token,
        [string]$Method,
        [string]$Path = '',
        [string]$Body,
        [int]$TimeoutSec = 3
    )
    $base  = "http://${DeviceIp}:16021/api/v1"
    $uri   = if ($Token) { "$base/$Token/$Path" } else { "$base/$Path" }
    $shown = if ($Token -and $Token.Length -gt 4) { "$base/****$($Token.Substring($Token.Length - 4))/$Path" } else { $uri }
    $bodyNote = if ($Body) { " body=$Body" } else { '' }
    Write-Log "REQUEST  $Method $shown$bodyNote (timeout ${TimeoutSec}s)" 'TRACE'

    $params = @{ Method = $Method; Uri = $uri; TimeoutSec = $TimeoutSec; UseBasicParsing = $true }
    if ($Body) { $params.Body = $Body; $params.ContentType = 'application/json' }

    $sw = [Diagnostics.Stopwatch]::StartNew()
    try {
        $resp = Invoke-WebRequest @params
        $sw.Stop()
        $text = if ($resp.Content -is [byte[]]) { [Text.Encoding]::UTF8.GetString($resp.Content) } else { [string]$resp.Content }
        Write-Log "RESPONSE $([int]$resp.StatusCode) in $($sw.ElapsedMilliseconds) ms, body=$(Format-Body $text)" 'TRACE'
        $parsed = $null
        if ($text) { try { $parsed = $text | ConvertFrom-Json } catch { } }
        return [pscustomobject]@{ Status = [int]$resp.StatusCode; Body = $parsed }
    } catch {
        $sw.Stop()
        $status = Get-HttpStatus $_
        if ($status) {
            $detail = if ($_.ErrorDetails -and $_.ErrorDetails.Message) { " body=$(Format-Body $_.ErrorDetails.Message)" } else { '' }
            Write-Log "RESPONSE $status (error) in $($sw.ElapsedMilliseconds) ms,$detail message=$($_.Exception.Message)" 'TRACE'
        } else {
            Write-Log "NO RESPONSE after $($sw.ElapsedMilliseconds) ms: $($_.Exception.Message)" 'TRACE'
        }
        throw
    }
}

function Test-NanoleafToken([string]$DeviceIp, [string]$Token) {
    # Returns 'Valid', 'Invalid' (device rejected the token) or 'Unreachable'
    $result = 'Unreachable'
    try {
        Invoke-Nanoleaf -DeviceIp $DeviceIp -Token $Token -Method 'GET' -TimeoutSec 5 | Out-Null
        $result = 'Valid'
    } catch {
        if ((Get-HttpStatus $_) -in 401, 403) { $result = 'Invalid' }
    }
    Write-Log "Token check for ${DeviceIp}: $result" 'TRACE'
    return $result
}

function Get-NanoleafPower([string]$DeviceIp, [string]$Token) {
    $r = Invoke-Nanoleaf -DeviceIp $DeviceIp -Token $Token -Method 'GET' -Path 'state/on' -TimeoutSec 5
    return [bool]$r.Body.value
}

function Set-NanoleafPower([string]$DeviceIp, [string]$Token, [bool]$PowerOn, [int]$TimeoutSec = 3) {
    $json = if ($PowerOn) { '{"on":{"value":true}}' } else { '{"on":{"value":false}}' }
    Invoke-Nanoleaf -DeviceIp $DeviceIp -Token $Token -Method 'PUT' -Path 'state' -Body $json -TimeoutSec $TimeoutSec | Out-Null
}

function Get-NewNanoleafToken([string]$DeviceIp) {
    try {
        $r = Invoke-Nanoleaf -DeviceIp $DeviceIp -Method 'POST' -Path 'new' -TimeoutSec 10
    } catch {
        if ((Get-HttpStatus $_) -eq 403) {
            throw ("The Nanoleaf at $DeviceIp is not in pairing mode.`n" +
                   "Hold the controller's power button for 5-7 seconds until the LED flashes, then run this again within 30 seconds.")
        }
        throw ("Could not reach the Nanoleaf at $DeviceIp ($($_.Exception.Message)).`n" +
               "Check the IP address, that the lights are powered, and that this PC can reach them (Test-NetConnection $DeviceIp -Port 16021).")
    }
    $token = $r.Body.auth_token
    if (-not $token) { throw 'The Nanoleaf did not return a token. Try pairing again.' }
    $script:KnownToken = $token
    return $token
}

function Test-InstalledCopyStale {
    if (-not $PSCommandPath -or ($PSCommandPath -eq $ScriptPath) -or -not (Test-Path $ScriptPath)) { return $false }
    return ((Get-FileHash $PSCommandPath).Hash -ne (Get-FileHash $ScriptPath).Hash)
}

function Save-Config([string]$DeviceIp, [string]$Token) {
    New-Item -ItemType Directory -Path $LogDir -Force | Out-Null
    @{ Ip = $DeviceIp; Token = $Token } | ConvertTo-Json | Set-Content $ConfigPath
    Write-Log "Saved settings to $ConfigPath (ip=$DeviceIp, token ends ...$($Token.Substring($Token.Length - 4)))" 'TRACE'
}

function Show-RenewSteps {
    Write-Log ("To get a new token:`n" +
        "  1. Hold the Nanoleaf controller's power button for 5-7 seconds until the LED flashes.`n" +
        "  2. Within 30 seconds, run from an Administrator PowerShell window:`n" +
        "       powershell -ExecutionPolicy Bypass -File `"$ScriptPath`" -NewToken") 'WARN'
}

# ---------- Start ----------
$mode = if ($Menu) { 'Menu' } elseif ($CheckTasks) { 'CheckTasks' } elseif ($Install) { 'Install' } elseif ($Uninstall) { 'Uninstall' } elseif ($NewToken) { 'NewToken' } `
        elseif ($Test) { 'Test' } elseif ($On) { 'TurnOn' } else { 'TurnOff' }
if ($Echo -and -not $Menu) { Write-Host "NanoleafOff v$ScriptVersion - mode: $mode   (log: $LogPath)" -ForegroundColor Cyan }
Write-Log ("RUN START mode=$mode version=$ScriptVersion script=$PSCommandPath user=$([Environment]::UserDomainName)\$([Environment]::UserName) " +
           "host=$env:COMPUTERNAME pid=$PID powershell=$($PSVersionTable.PSVersion) interactive=$([Environment]::UserInteractive)") 'TRACE'

# Scheduled tasks run the installed copy, so tell the user if it is not the file they are running
if (-not ($Install -or $Uninstall -or $Menu) -and (Test-InstalledCopyStale)) {
    Write-Log ("The installed copy ($ScriptPath) is different from the file you are running. " +
               "The scheduled tasks use the installed copy. Run this file with -Install to update it.") 'WARN'
}

# ---------- Menu (one-click interface) ----------
if ($Menu) {
    function Invoke-Self([string[]]$Arguments, [switch]$Elevated) {
        # Runs this script again with other switches; elevated ones show the Windows permission prompt
        $base = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $PSCommandPath) + $Arguments
        if ($Elevated -and -not (Test-IsAdmin)) {
            $quoted = $base | ForEach-Object { if ($_ -match '\s') { "`"$_`"" } else { $_ } }
            try {
                Start-Process -FilePath 'powershell.exe' -ArgumentList ($quoted + '-Pause') -Verb RunAs -Wait
            } catch {
                Write-Host 'Administrator permission was not granted, so nothing was changed.' -ForegroundColor Yellow
            }
        } else {
            & powershell.exe @base
        }
    }
    function Wait-Key { Read-Host 'Press Enter to return to the menu' | Out-Null }

    while ($true) {
        Clear-Host
        Write-Host '=== Nanoleaf Shapes control ===' -ForegroundColor Cyan
        $cfgFile = if (Test-Path $ConfigPath) { $ConfigPath } elseif (Test-Path $LegacyConfigPath) { $LegacyConfigPath } else { $null }
        $cfg = $null
        if ($cfgFile) { try { $cfg = Get-Content $cfgFile -Raw | ConvertFrom-Json } catch { } }
        if ($cfg) {
            Write-Host "Device $($cfg.Ip), token ends ...$($cfg.Token.Substring($cfg.Token.Length - 4))"
        } else {
            Write-Host 'Not set up yet. Choose 3 first.' -ForegroundColor Yellow
        }
        # Standard users cannot see tasks that run as LOCAL SERVICE, so also use the marker written at install
        $found = @(Get-ScheduledTask -TaskName $TaskName, $OnTaskName -ErrorAction SilentlyContinue).Count
        $stateFile = Join-Path $LogDir 'install-state.json'
        $marker = $null
        if (Test-Path $stateFile) { try { $marker = Get-Content $stateFile -Raw | ConvertFrom-Json } catch { } }
        if ($found -eq 2 -or $marker) {
            $when = if ($marker) { " (installed $($marker.Installed))" } else { '' }
            Write-Host "Lights follow this PC (on at startup, off at shutdown): installed$when" -ForegroundColor Green
        } else {
            Write-Host 'Lights follow this PC (on at startup, off at shutdown): not installed, choose 3' -ForegroundColor Yellow
        }
        $lastAuto = $null
        if (Test-Path $LogPath) {
            $m = Select-String -Path $LogPath -Pattern 'RUN START mode=(\w+).*LOCAL SERVICE' | Select-Object -Last 1
            if ($m) { $lastAuto = '{0} ({1})' -f $m.Line.Substring(0, 19), $m.Matches[0].Groups[1].Value }
        }
        Write-Host ('Last automatic run: ' + $(if ($lastAuto) { $lastAuto } else { 'none yet (restart your PC, then look here again)' }))
        if (Test-InstalledCopyStale) {
            Write-Host 'The installed script is older than this one. Choose 3 to update it.' -ForegroundColor Yellow
        }
        Write-Host ''
        Write-Host ' 1  Check token and test the lights'
        Write-Host ' 2  Get a new token'
        Write-Host ' 3  Install or update (asks for administrator permission)'
        Write-Host ' 4  Turn lights on now'
        Write-Host ' 5  Turn lights off now'
        Write-Host ' 6  View log'
        Write-Host ' 7  Uninstall (asks for administrator permission)'
        Write-Host ' 8  Check automation status (asks for administrator permission)'
        Write-Host ' Q  Quit'
        Write-Host ''
        $choice = (Read-Host 'Choose').Trim().ToUpper()
        switch ($choice) {
            '1' { Invoke-Self @('-Test'); Wait-Key }
            '2' {
                Read-Host 'Put the Nanoleaf in pairing mode first (hold its power button 5-7 seconds until the LED flashes), then press Enter' | Out-Null
                Invoke-Self @('-NewToken')
                Wait-Key
            }
            '3' {
                $default = if ($cfg) { [string]$cfg.Ip } else { '' }
                $prompt  = if ($default) { "Nanoleaf IP address [$default]" } else { 'Nanoleaf IP address (for example 192.168.0.78)' }
                $ipIn = (Read-Host $prompt).Trim()
                if (-not $ipIn) { $ipIn = $default }
                if (-not $ipIn) { Write-Host 'An IP address is needed.' -ForegroundColor Yellow }
                else { Invoke-Self @('-Install', '-Ip', $ipIn) -Elevated }
                Wait-Key
            }
            '4' { Invoke-Self @('-On'); Wait-Key }
            '5' { Invoke-Self @(); Wait-Key }
            '6' {
                if (Test-Path $LogPath) { Start-Process notepad.exe -ArgumentList "`"$LogPath`"" }
                else { Write-Host "No log yet ($LogPath)." -ForegroundColor Yellow; Wait-Key }
            }
            '7' {
                if ((Read-Host 'Remove the start/stop automation? Type Y to confirm').Trim().ToUpper() -eq 'Y') {
                    Invoke-Self @('-Uninstall') -Elevated
                }
                Wait-Key
            }
            '8' { Invoke-Self @('-CheckTasks') -Elevated; Wait-Key }
            'Q' { Exit-Run 0 }
        }
    }
}

# ---------- Check the scheduled tasks ----------
if ($CheckTasks) {
    if (-not (Test-IsAdmin)) {
        Write-Log 'Not running as Administrator, so the tasks may be hidden from this check. Use menu option 8, or an Administrator window.' 'WARN'
    }
    foreach ($n in $TaskName, $OnTaskName) {
        $t = Get-ScheduledTask -TaskName $n -ErrorAction SilentlyContinue
        if (-not $t) { Write-Log "Task '$n': NOT FOUND. Choose Install in the menu." 'ERROR'; continue }
        $i = Get-ScheduledTaskInfo -TaskName $n
        Write-Log ("Task '$n': state=$($t.State), runs as $($t.Principal.UserId), last run $($i.LastRunTime), " +
                   "last result $($i.LastTaskResult) (0 = success), next run $($i.NextRunTime)") 'INFO'
    }
    Exit-Run 0
}

# ---------- Uninstall ----------
if ($Uninstall) {
    Unregister-ScheduledTask -TaskName $TaskName, $OnTaskName -Confirm:$false -ErrorAction SilentlyContinue
    if (Test-Path $InstallDir) { Remove-Item $InstallDir -Recurse -Force }
    Remove-Item (Join-Path $LogDir 'install-state.json') -Force -ErrorAction SilentlyContinue
    Write-Log "Uninstalled. The log folder was kept: $LogDir" 'INFO'
    Exit-Run 0
}

# ---------- Install ----------
if ($Install) {
    if (-not (Test-IsAdmin)) { throw 'Run this from an Administrator PowerShell window.' }
    if (-not $Ip)            { throw 'Pass your Nanoleaf IP address with -Ip.' }

    # Reuse the saved token only if it is for this IP and the device still accepts it
    $token = $null
    $oldConfigFile = if (Test-Path $ConfigPath) { $ConfigPath } elseif (Test-Path $LegacyConfigPath) { $LegacyConfigPath } else { $null }
    if ($oldConfigFile) {
        $old = Get-Content $oldConfigFile -Raw | ConvertFrom-Json
        $script:KnownToken = $old.Token
        if ($old.Ip -eq $Ip -and (Test-NanoleafToken $Ip $old.Token) -eq 'Valid') {
            $token = $old.Token
            Write-Log 'Saved token still works; reusing it.' 'INFO'
        }
    }
    if (-not $token) {
        Read-Host 'Hold the Nanoleaf power button 5-7 seconds until the LED flashes, then press Enter'
        $token = Get-NewNanoleafToken $Ip
    }

    Save-Config $Ip $token
    if (Test-Path $LegacyConfigPath) { Remove-Item $LegacyConfigPath -Force }   # settings now live in $LogDir
    New-Item -ItemType Directory -Path $InstallDir -Force | Out-Null
    if ($PSCommandPath -ne $ScriptPath) { Copy-Item $PSCommandPath $ScriptPath -Force }

    # Data folder (settings + log). The tasks run as LOCAL SERVICE and need to write the log;
    # normal users may also change the settings and log here so -Test/-NewToken need no admin.
    # The script itself stays in Program Files, where only administrators can change it.
    New-Item -ItemType Directory -Path $LogDir -Force | Out-Null
    & icacls.exe $LogDir /grant '*S-1-5-19:(OI)(CI)M' /grant '*S-1-5-32-545:(OI)(CI)M' | Out-Null   # LOCAL SERVICE, Users

    # Trigger on System log event 1074 (shutdown or restart initiated)
    $class   = Get-CimClass -ClassName MSFT_TaskEventTrigger -Namespace Root/Microsoft/Windows/TaskScheduler
    $trigger = New-CimInstance -CimClass $class -ClientOnly
    $trigger.Enabled = $true
    $trigger.Subscription = "<QueryList><Query Id='0' Path='System'><Select Path='System'>*[System[Provider[@Name='User32'] and EventID=1074]]</Select></Query></QueryList>"

    $action = New-ScheduledTaskAction -Execute 'powershell.exe' `
        -Argument "-NoProfile -NonInteractive -ExecutionPolicy Bypass -File `"$ScriptPath`""
    # Low-privilege built-in account; works even if nobody is signed in
    $principal = New-ScheduledTaskPrincipal -UserId 'NT AUTHORITY\LOCAL SERVICE' -LogonType ServiceAccount
    $settings  = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries `
        -ExecutionTimeLimit (New-TimeSpan -Minutes 1) -Priority 4

    Register-ScheduledTask -TaskName $TaskName -Action $action -Trigger $trigger `
        -Principal $principal -Settings $settings -Force | Out-Null

    # AtStartup covers restarts and full boots; AtLogOn covers Fast Startup
    $onTriggers = @((New-ScheduledTaskTrigger -AtStartup), (New-ScheduledTaskTrigger -AtLogOn))
    $onAction   = New-ScheduledTaskAction -Execute 'powershell.exe' `
        -Argument "-NoProfile -NonInteractive -ExecutionPolicy Bypass -File `"$ScriptPath`" -On"
    $onSettings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries `
        -ExecutionTimeLimit (New-TimeSpan -Minutes 3) -Priority 4

    Register-ScheduledTask -TaskName $OnTaskName -Action $onAction -Trigger $onTriggers `
        -Principal $principal -Settings $onSettings -Force | Out-Null

    # Verify the tasks really exist now, and leave a marker that standard users can read
    foreach ($n in $TaskName, $OnTaskName) {
        $t = Get-ScheduledTask -TaskName $n -ErrorAction SilentlyContinue
        if (-not $t) { throw "Registration finished, but the task '$n' was not found afterwards." }
        Write-Log "Task '$n' is registered (state: $($t.State), runs as: $($t.Principal.UserId))" 'INFO'
    }
    @{ Installed = (Get-Date -Format 'yyyy-MM-dd HH:mm'); Version = $ScriptVersion; Tasks = @($TaskName, $OnTaskName) } |
        ConvertTo-Json | Set-Content (Join-Path $LogDir 'install-state.json')

    Write-Log 'Installed. Run the script with -Test to check the connection and the lights.' 'INFO'
    Exit-Run 0
}

# ---------- Everything below needs the saved config ----------
$ActiveConfig = if (Test-Path $ConfigPath) { $ConfigPath } elseif (Test-Path $LegacyConfigPath) { $LegacyConfigPath } else { $null }
if (-not $ActiveConfig) {
    Write-Log "No saved settings found at $ConfigPath. Run the script with -Install -Ip <your Nanoleaf IP> as Administrator first (or choose Install in the menu)." 'ERROR'
    Exit-Run 1
}
$config = Get-Content $ActiveConfig -Raw | ConvertFrom-Json
$script:KnownToken = $config.Token
Write-Log "Loaded settings from ${ActiveConfig}: ip=$($config.Ip), token ends ...$($config.Token.Substring($config.Token.Length - 4))" 'TRACE'

# ---------- Get a new token ----------
if ($NewToken) {
    $deviceIp = if ($Ip) { $Ip } else { $config.Ip }
    try {
        $newToken = Get-NewNanoleafToken $deviceIp
    } catch {
        Write-Log "Could not get a new token: $($_.Exception.Message)" 'ERROR'
        Exit-Run 1
    }
    if ((Test-NanoleafToken $deviceIp $newToken) -ne 'Valid') {
        Write-Log 'Got a token, but the device did not accept it when tested. Try again.' 'ERROR'
        Exit-Run 1
    }
    Save-Config $deviceIp $newToken
    Write-Log "New token saved for $deviceIp and it works." 'INFO'
    Exit-Run 0
}

# ---------- Check the saved token, then test control ----------
if ($Test) {
    switch (Test-NanoleafToken $config.Ip $config.Token) {
        'Valid' {
            Write-Log "Token is valid for $($config.Ip)." 'INFO'
            # Prove we can control the lights: flip them, confirm the change, then put them back
            $original = $null
            try {
                $original = Get-NanoleafPower $config.Ip $config.Token
                $target   = -not $original
                $now      = if ($original) { 'on' } else { 'off' }
                $then     = if ($target)   { 'on' } else { 'off' }
                Write-Log "Lights are currently $now. Switching them $then..." 'INFO'
                Set-NanoleafPower $config.Ip $config.Token $target
                Start-Sleep -Seconds 1
                $readBack = Get-NanoleafPower $config.Ip $config.Token
                if ($readBack -ne $target) {
                    throw "The device accepted the command but still reports the lights as $(if ($readBack) { 'on' } else { 'off' })."
                }
                Write-Log "Confirmed: lights are now $then. Restoring them to $now in 3 seconds..." 'INFO'
                Start-Sleep -Seconds 3
                Set-NanoleafPower $config.Ip $config.Token $original
                Write-Log "Control test passed. Lights are back $now." 'INFO'
                Exit-Run 0
            } catch {
                Write-Log "Token is valid, but the control test failed: $($_.Exception.Message)" 'ERROR'
                if ($null -ne $original) {
                    try { Set-NanoleafPower $config.Ip $config.Token $original } catch { }
                }
                Exit-Run 4
            }
        }
        'Invalid' {
            Write-Log "The Nanoleaf at $($config.Ip) rejected the saved token." 'ERROR'
            Show-RenewSteps
            Exit-Run 2
        }
        default {
            Write-Log ("Could not reach the Nanoleaf at $($config.Ip), so the token could not be checked.`n" +
                       "Check that the lights are powered and that the IP address is right " +
                       "(Test-NetConnection $($config.Ip) -Port 16021). If the address changed, run -NewToken -Ip <new IP>.") 'ERROR'
            Exit-Run 3
        }
    }
}

# ---------- Turn the lights on (-On) or off (default) ----------
$verb     = if ($On) { 'on' } else { 'off' }
# The network may take a while at boot, so retry longer when turning on
$attempts = if ($On) { 30 } else { 3 }
$delayMs  = if ($On) { 2000 } else { 300 }

foreach ($attempt in 1..$attempts) {
    try {
        Write-Log "Attempt $attempt of ${attempts}: turning lights $verb" 'TRACE'
        Set-NanoleafPower $config.Ip $config.Token ([bool]$On) 2
        Write-Log "Lights turned $verb." 'INFO'
        Exit-Run 0
    } catch {
        if ((Get-HttpStatus $_) -in 401, 403) {
            # Retrying cannot fix a rejected token, so stop and say how to fix it
            Write-Log "Could not turn the lights ${verb}: the Nanoleaf at $($config.Ip) rejected the saved token." 'ERROR'
            Show-RenewSteps
            Exit-Run 2
        }
        Write-Log "Attempt $attempt failed: $($_.Exception.Message)" 'TRACE'
        Start-Sleep -Milliseconds $delayMs
    }
}
Write-Log "Could not turn the lights ${verb}: the Nanoleaf at $($config.Ip) did not respond after $attempts attempts. Run -Test to diagnose." 'ERROR'
Exit-Run 1