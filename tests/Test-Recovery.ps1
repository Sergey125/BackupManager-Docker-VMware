$ErrorActionPreference = 'Stop'
$source = Join-Path $PSScriptRoot '..\Scripts\Backup-Docker.ps1'
$tokens = $null; $errors = $null
$ast = [Management.Automation.Language.Parser]::ParseFile($source, [ref]$tokens, [ref]$errors)
if ($errors.Count) { throw ($errors | Out-String) }
$function = $ast.Find({ param($n) $n -is [Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq 'Restore-BackupContainers' }, $true)
Invoke-Expression $function.Extent.Text
function Start-Sleep { param($Seconds) }
function Write-Log { param($msg) $script:messages += $msg }
function D {
    $global:LASTEXITCODE = 0
    $op = $args[0]; $name = $args[-1]
    if ($op -eq 'start') {
        $script:starts += $name
        if ($name -eq 'app' -and @($script:starts | Where-Object { $_ -eq 'app' }).Count -eq 1) {
            $global:LASTEXITCODE = 1; return 'simulated transient network error'
        }
        $script:up[$name] = $true; return $name
    }
    if ($op -eq 'ps') {
        if ($script:failRead) { $global:LASTEXITCODE = 1; return 'engine unavailable' }
        return @($script:up.Keys | Where-Object { $script:up[$_] })
    }
    if ($op -eq 'inspect') {
        switch ($args[2]) {
            '{{json .State}}' { return ('{"Running":' + ([string][bool]$script:up[$name]).ToLowerInvariant() + ',"Restarting":false}') }
            '{{.HostConfig.NetworkMode}}' { if ($name -eq 'app') { return 'container:vpn' }; return 'bridge' }
            '{{.State.Running}}' { return ([string][bool]$script:up[$name]).ToLowerInvariant() }
            '{{.State.Running}} {{.State.Restarting}}' { return (([string][bool]$script:up[$name]).ToLowerInvariant() + ' false') }
        }
    }
    throw "Unexpected mock call: $args"
}
$script:messages = @(); $script:starts = @(); $script:up = @{app=$false;vpn=$false;other=$false}; $script:failRead = $false
$result = @(Restore-BackupContainers @('app','vpn') -DelaySeconds 0)
if ($result.Count -or ($script:starts -join ',') -ne 'vpn,app,app' -or $script:up.other) { throw 'Dependency/retry/isolation test failed' }
'PASS: VPN starts before dependent; transient failure retried; unrelated container untouched'
$script:starts = @()
$result = @(Restore-BackupContainers @('app','vpn') -DelaySeconds 0)
if ($result.Count -or $script:starts.Count) { throw 'Already-running test failed' }
'PASS: already running containers are not restarted'
$script:up.app = $false
$result = @(Restore-BackupContainers @('app') -Attempts 1 -DelaySeconds 0)
if (($result -join ',') -ne 'app') { throw 'Exhausted retry test failed' }
'PASS: failed container remains in final failure list'
$script:failRead = $true
$result = @(Restore-BackupContainers @('vpn') -Attempts 2 -DelaySeconds 0)
if (($result -join ',') -ne 'vpn') { throw 'Engine unavailable test failed' }
'PASS: engine read failure never reported as recovery success'

