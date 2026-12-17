#Requires -Version 7.2
<#
.SYNOPSIS
    Standard Azure Container Apps deployment for every MCP server in this repo.
.DESCRIPTION
    Each server's deploy.ps1 imports this module and calls Invoke-McpDeployment
    with a small configuration hashtable. The module:
      * checks prerequisites and the Azure login,
      * prompts for every resource (subscription, resource group, Container Apps
        environment, container registry, container app), always offering to use
        an existing resource or create a new one,
      * builds the image remotely with `az acr build` (no local Docker needed),
      * creates or updates the container app and stores secrets as ACA secrets,
      * probes the deployed endpoint and prints a ready-to-use client config.
    See DEPLOYMENT.md in the repository root for the full standard.
#>

$ErrorActionPreference = 'Stop'

#region Terminal UX ---------------------------------------------------------

$script:Interactive = -not ([Console]::IsInputRedirected -or [Console]::IsOutputRedirected)
$script:UseColor = -not ($env:NO_COLOR -or [Console]::IsOutputRedirected)

function Get-Style([string]$Name) {
    if (-not $script:UseColor) { return '' }
    switch ($Name) {
        'accent' { $PSStyle.Foreground.BrightMagenta }
        'info'   { $PSStyle.Foreground.BrightCyan }
        'ok'     { $PSStyle.Foreground.BrightGreen }
        'warn'   { $PSStyle.Foreground.BrightYellow }
        'err'    { $PSStyle.Foreground.BrightRed }
        'dim'    { $PSStyle.Foreground.BrightBlack }
        'bold'   { $PSStyle.Bold }
        'reset'  { $PSStyle.Reset }
    }
}

function Format-Text([string]$Text, [string[]]$Styles) {
    if (-not $script:UseColor) { return $Text }
    (($Styles | ForEach-Object { Get-Style $_ }) -join '') + $Text + (Get-Style 'reset')
}

function Write-Banner([string]$Title, [string]$Subtitle) {
    $width = [Math]::Max($Title.Length, $Subtitle.Length) + 4
    $line = '─' * $width
    Write-Host ''
    Write-Host (Format-Text "╭$line╮" 'accent')
    Write-Host ((Format-Text '│  ' 'accent') + (Format-Text $Title.PadRight($width - 2) 'bold') + (Format-Text '│' 'accent'))
    Write-Host ((Format-Text '│  ' 'accent') + (Format-Text $Subtitle.PadRight($width - 2) 'dim') + (Format-Text '│' 'accent'))
    Write-Host (Format-Text "╰$line╯" 'accent')
}

function Write-Section([string]$Number, [string]$Title) {
    Write-Host ''
    Write-Host ((Format-Text " $Number " 'accent', 'bold') + (Format-Text $Title 'bold'))
    Write-Host (Format-Text (' ' + ('─' * ($Title.Length + $Number.Length + 2))) 'dim')
}

function Write-Ok([string]$Text) { Write-Host ((Format-Text '  ✔ ' 'ok') + $Text) }
function Write-Info([string]$Text) { Write-Host ((Format-Text '  ℹ ' 'info') + $Text) }
function Write-Warn([string]$Text) { Write-Host ((Format-Text '  ⚠ ' 'warn') + $Text) }
function Write-Fail([string]$Text) { Write-Host ((Format-Text '  ✖ ' 'err') + $Text) }

function Write-Panel([string]$Title, [System.Collections.Specialized.OrderedDictionary]$Rows) {
    $keyWidth = ($Rows.Keys | Measure-Object -Property Length -Maximum).Maximum
    Write-Host ''
    Write-Host ('  ' + (Format-Text $Title 'bold'))
    foreach ($key in $Rows.Keys) {
        Write-Host ('  ' + (Format-Text ($key.PadRight($keyWidth)) 'dim') + '  ' + $Rows[$key])
    }
}

function Assert-Interactive([string]$What) {
    if (-not $script:Interactive) {
        throw "$What requires an interactive terminal. Pass the value as a parameter and use -NonInteractive."
    }
}

function Read-Selection {
    <#
      Arrow-key menu with type-to-filter. Items are hashtables with Label, Detail and Value.
      Returns the selected item. Requires an interactive console (see Assert-Interactive).
    #>
    param(
        [Parameter(Mandatory)][string]$Title,
        [Parameter(Mandatory)][object[]]$Items,
        [int]$Default = 0
    )
    Assert-Interactive $Title
    Write-Host ((Format-Text '? ' 'accent', 'bold') + (Format-Text $Title 'bold'))

    $page = [Math]::Min(10, $Items.Count)
    $height = $page + 2
    $filter = ''
    $index = [Math]::Max(0, [Math]::Min($Default, $Items.Count - 1))
    $top = 0
    $first = $true
    $cursorVisible = $true
    try { $cursorVisible = [Console]::CursorVisible; [Console]::CursorVisible = $false } catch { $null = $_ }
    try {
        while ($true) {
            $view = if ($filter) {
                @($Items | Where-Object { "$($_.Label) $($_.Detail)" -like "*$filter*" })
            } else { $Items }
            if ($view.Count -eq 0) { $index = 0 } else { $index = [Math]::Max(0, [Math]::Min($index, $view.Count - 1)) }
            if ($index -lt $top) { $top = $index }
            if ($index -ge $top + $page) { $top = $index - $page + 1 }
            $top = [Math]::Max(0, [Math]::Min($top, [Math]::Max(0, $view.Count - $page)))

            $lines = [System.Collections.Generic.List[string]]::new()
            $hint = '↑/↓ move · type to filter · Enter select · Esc cancel'
            if ($filter) { $hint = "filter: $filter  ·  Backspace clears" }
            $lines.Add('  ' + (Format-Text $hint 'dim'))
            for ($i = $top; $i -lt [Math]::Min($top + $page, $view.Count); $i++) {
                $item = $view[$i]
                $detail = if ($item.Detail) { '  ' + (Format-Text $item.Detail 'dim') } else { '' }
                if ($i -eq $index) {
                    $lines.Add((Format-Text '  ❯ ' 'accent', 'bold') + (Format-Text $item.Label 'accent', 'bold') + $detail)
                } else {
                    $lines.Add('    ' + $item.Label + $detail)
                }
            }
            if ($view.Count -eq 0) { $lines.Add('    ' + (Format-Text '(no matches)' 'dim')) }
            $more = $view.Count - ($top + $page)
            $lines.Add($(if ($top -gt 0 -or $more -gt 0) {
                '  ' + (Format-Text "… $($view.Count) items, showing $($top + 1)-$([Math]::Min($top + $page, $view.Count))" 'dim')
            } else { '' }))
            while ($lines.Count -lt $height) { $lines.Add('') }

            if (-not $first) { [Console]::Write("`e[$($height)A") }
            $first = $false
            foreach ($line in $lines) { [Console]::Write("`e[2K$line`n") }

            $key = [Console]::ReadKey($true)
            switch ($key.Key) {
                'UpArrow' { $index = if ($index -le 0) { [Math]::Max(0, $view.Count - 1) } else { $index - 1 } }
                'DownArrow' { $index = if ($index -ge $view.Count - 1) { 0 } else { $index + 1 } }
                'PageUp' { $index -= $page }
                'PageDown' { $index += $page }
                'Home' { $index = 0 }
                'End' { $index = $view.Count - 1 }
                'Escape' { throw [System.OperationCanceledException]::new('Deployment cancelled.') }
                'Backspace' { if ($filter) { $filter = $filter.Substring(0, $filter.Length - 1); $index = 0 } }
                'Enter' {
                    if ($view.Count -gt 0) {
                        $selected = $view[$index]
                        [Console]::Write("`e[$($height + 1)A`e[0J")
                        Write-Host ((Format-Text '✔ ' 'ok') + (Format-Text $Title 'bold') + (Format-Text ' · ' 'dim') + (Format-Text $selected.Label 'info'))
                        return $selected
                    }
                }
                default {
                    if (-not [char]::IsControl($key.KeyChar)) { $filter += $key.KeyChar; $index = 0 }
                }
            }
        }
    } finally {
        try { [Console]::CursorVisible = $cursorVisible } catch { $null = $_ }
    }
}

function Read-Text {
    param(
        [Parameter(Mandatory)][string]$Prompt,
        [string]$Default,
        [string]$Pattern,
        [string]$PatternHelp,
        [scriptblock]$Validate,
        [switch]$Secret
    )
    Assert-Interactive $Prompt
    while ($true) {
        $label = (Format-Text '? ' 'accent', 'bold') + (Format-Text $Prompt 'bold')
        if ($Default -and -not $Secret) { $label += Format-Text " ($Default)" 'dim' }
        Write-Host "$label " -NoNewline
        $value = if ($Secret) { Read-Host -MaskInput } else { Read-Host }
        if (-not $value) { $value = $Default }
        if (-not $value) { Write-Fail 'A value is required.'; continue }
        if ($Pattern -and $value -notmatch $Pattern) { Write-Fail $PatternHelp; continue }
        if ($Validate) {
            $problem = & $Validate $value
            if ($problem) { Write-Fail $problem; continue }
        }
        return $value
    }
}

function Read-Confirm([string]$Prompt, [bool]$Default = $true) {
    Assert-Interactive $Prompt
    $suffix = if ($Default) { '[Y/n]' } else { '[y/N]' }
    Write-Host ((Format-Text '? ' 'accent', 'bold') + (Format-Text $Prompt 'bold') + ' ' + (Format-Text $suffix 'dim') + ' ') -NoNewline
    $answer = Read-Host
    if (-not $answer) { return $Default }
    return $answer -match '^(y|yes)$'
}

function Invoke-Az {
    <#
      Runs an az command on a background thread while showing a spinner and elapsed time.
      Returns parsed JSON with -Json, otherwise the stdout text. Throws with the CLI error on failure.
    #>
    param(
        [Parameter(Mandatory)][string]$Title,
        [Parameter(Mandatory)][string[]]$Arguments,
        [switch]$Json,
        [switch]$AllowFailure,
        [switch]$Quiet
    )
    $azArgs = $Arguments + @('--only-show-errors')
    if ($Json) { $azArgs += @('--output', 'json') }
    $job = Start-ThreadJob -ArgumentList (, $azArgs) -ScriptBlock {
        param($a)
        $all = & az @a 2>&1
        [pscustomobject]@{
            Code = $LASTEXITCODE
            Out  = ($all | Where-Object { $_ -isnot [System.Management.Automation.ErrorRecord] }) -join "`n"
            Err  = ($all | Where-Object { $_ -is [System.Management.Automation.ErrorRecord] } | ForEach-Object { $_.ToString() }) -join "`n"
        }
    }
    $timer = [System.Diagnostics.Stopwatch]::StartNew()
    $frames = '⠋⠙⠹⠸⠼⠴⠦⠧⠇⠏'.ToCharArray()
    if ($script:Interactive) {
        $i = 0
        try { [Console]::CursorVisible = $false } catch { $null = $_ }
        while ($job.State -in 'NotStarted', 'Running') {
            $seconds = [int]$timer.Elapsed.TotalSeconds
            [Console]::Write("`r`e[2K  " + (Format-Text $frames[$i++ % $frames.Length] 'accent') + " $Title " + (Format-Text "${seconds}s" 'dim'))
            Start-Sleep -Milliseconds 90
        }
        [Console]::Write("`r`e[2K")
        try { [Console]::CursorVisible = $true } catch { $null = $_ }
    } elseif (-not $Quiet) {
        Write-Host "  … $Title"
    }
    $result = Receive-Job $job -Wait -AutoRemoveJob
    $elapsed = Format-Text " $([int]$timer.Elapsed.TotalSeconds)s" 'dim'
    if ($result.Code -ne 0) {
        if ($AllowFailure) { return $null }
        Write-Fail "$Title$elapsed"
        $detail = (@($result.Err, $result.Out) | Where-Object { $_ }) -join "`n"
        ($detail -split "`n" | Select-Object -Last 25) | ForEach-Object { Write-Host (Format-Text "    $_" 'dim') }
        throw "az $($Arguments[0..1] -join ' ') failed (exit code $($result.Code))."
    }
    if (-not $Quiet) { Write-Ok "$Title$elapsed" }
    if ($Json) {
        if (-not $result.Out.Trim()) { return $null }
        return $result.Out | ConvertFrom-Json
    }
    return $result.Out
}

#endregion

#region Resource prompts ----------------------------------------------------

$script:Locations = @('westeurope', 'northeurope', 'swedencentral', 'germanywestcentral', 'francecentral',
    'uksouth', 'eastus', 'eastus2', 'westus2', 'westus3', 'australiaeast', 'japaneast')

function Select-Resource {
    <#
      Standard "use existing or create new" prompt. Existing items are hashtables with Label, Detail, Value.
      Returns @{ IsNew; Value } where Value is the chosen item's Value or the new name.
    #>
    param(
        [Parameter(Mandatory)][string]$Kind,
        [object[]]$Existing = @(),
        [string]$Preferred,
        [Parameter(Mandatory)][string]$NewDefault,
        [string]$Pattern,
        [string]$PatternHelp,
        [scriptblock]$ValidateNew,
        [switch]$NonInteractive
    )
    $match = if ($Preferred) { $Existing | Where-Object { $_.Label -eq $Preferred } | Select-Object -First 1 } else { $null }
    if ($NonInteractive) {
        if ($match) { Write-Ok "$Kind · $($match.Label) (existing)"; return @{ IsNew = $false; Value = $match.Value } }
        if ($Preferred) { Write-Info "$Kind · $Preferred (will be created)"; return @{ IsNew = $true; Value = $Preferred } }
        if ($Existing.Count -eq 1) { Write-Ok "$Kind · $($Existing[0].Label) (only existing)"; return @{ IsNew = $false; Value = $Existing[0].Value } }
        throw "$Kind is ambiguous. Pass it as a parameter in -NonInteractive mode."
    }
    $createItem = @{ Label = "＋ Create a new $($Kind.ToLower())"; Detail = ''; Value = '__new__' }
    $items = @($createItem) + @($Existing)
    $default = if ($match) { [array]::IndexOf($items, $match) } elseif ($Existing.Count -gt 0) { 1 } else { 0 }
    $choice = Read-Selection -Title $Kind -Items $items -Default $default
    if ($choice.Value -ne '__new__') { return @{ IsNew = $false; Value = $choice.Value } }
    $name = Read-Text -Prompt "Name for the new $($Kind.ToLower())" -Default $(if ($Preferred -and -not $match) { $Preferred } else { $NewDefault }) `
        -Pattern $Pattern -PatternHelp $PatternHelp -Validate $ValidateNew
    return @{ IsNew = $true; Value = $name }
}

function Select-Location([string]$Default, [switch]$NonInteractive) {
    if ($NonInteractive) {
        if (-not $Default) { throw 'Pass -Location to create new resources in -NonInteractive mode.' }
        return $Default
    }
    $items = @($script:Locations | ForEach-Object { @{ Label = $_; Detail = ''; Value = $_ } }) + @(@{ Label = 'Other…'; Detail = 'type a region name'; Value = '__other__' })
    $index = [Math]::Max(0, [array]::IndexOf($script:Locations, $(if ($Default) { $Default } else { 'westeurope' })))
    $choice = Read-Selection -Title 'Azure region for new resources' -Items $items -Default $index
    if ($choice.Value -ne '__other__') { return $choice.Value }
    return Read-Text -Prompt 'Region name (e.g. centralus)' -Pattern '^[a-z0-9]+$' -PatternHelp 'Use the short region name, e.g. westeurope.'
}

function Resolve-SecretValue {
    param([hashtable]$Secret, [bool]$HasCurrent, [switch]$NonInteractive)
    $envValue = [Environment]::GetEnvironmentVariable($Secret.Name)
    if ($NonInteractive) {
        if ($envValue) { return @{ Action = 'set'; Value = $envValue; Generated = $false } }
        if ($HasCurrent) { return @{ Action = 'keep' } }
        if ($Secret.Generate) { return @{ Action = 'set'; Value = New-RandomKey; Generated = $true } }
        throw "Secret $($Secret.Name) has no value. Set the $($Secret.Name) environment variable."
    }
    $items = @()
    if ($HasCurrent) { $items += @{ Label = 'Keep the current value'; Detail = 'recommended for updates'; Value = 'keep' } }
    if ($Secret.Generate) { $items += @{ Label = 'Generate a new random value'; Detail = 'shown once after deployment'; Value = 'generate' } }
    $items += @{ Label = 'Enter a value'; Detail = 'input is masked'; Value = 'enter' }
    $choice = Read-Selection -Title "$($Secret.Name) · $($Secret.Description)" -Items $items
    switch ($choice.Value) {
        'keep' { return @{ Action = 'keep' } }
        'generate' { return @{ Action = 'set'; Value = New-RandomKey; Generated = $true } }
        'enter' { return @{ Action = 'set'; Value = (Read-Text -Prompt "Value for $($Secret.Name)" -Secret); Generated = $false } }
    }
}

function New-RandomKey {
    $bytes = [byte[]]::new(32)
    [System.Security.Cryptography.RandomNumberGenerator]::Fill($bytes)
    return [Convert]::ToBase64String($bytes).TrimEnd('=').Replace('+', '-').Replace('/', '_')
}

function Get-SecretRefName([string]$EnvName) { return $EnvName.ToLower().Replace('_', '-') }

#endregion

function Invoke-McpDeployment {
    <#
    .SYNOPSIS
        Deploy an MCP server folder to Azure Container Apps using the repo standard.
    .PARAMETER Config
        Hashtable describing the server:
          Name          Display name (e.g. 'Weather MCP').
          SourcePath    Folder containing the Dockerfile (usually $PSScriptRoot).
          DefaultAppName  Default container app / image repository name.
          Port          Container port the server listens on.
          Cpu, Memory   Defaults for new apps (e.g. 0.5, '1Gi').
          MinReplicas, MaxReplicas  Defaults for new apps.
          EnvVars       Hashtable of plain environment variables.
          Secrets       Array of @{ Name; Description; Generate } stored as ACA secrets.
          Endpoints     Array of @{ Path; Label; Probe } printed after deployment.
          AuthHeader    Optional header name clients must send (e.g. 'x-api-key').
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][hashtable]$Config,
        [string]$SubscriptionId,
        [string]$Location,
        [string]$ResourceGroup,
        [string]$Environment,
        [string]$Registry,
        [string]$AppName,
        [switch]$NonInteractive
    )
    $ni = [bool]$NonInteractive
    try {
        Write-Banner "Deploy $($Config.Name)" 'Azure Container Apps · repo standard deployment'

        # 1 ── Prerequisites ────────────────────────────────────────────────
        Write-Section '1' 'Prerequisites'
        if (-not (Get-Command az -ErrorAction SilentlyContinue)) { throw 'Azure CLI (az) is not installed: https://aka.ms/azcli' }
        $dockerfile = Join-Path $Config.SourcePath 'Dockerfile'
        if (-not (Test-Path $dockerfile)) { throw "No Dockerfile in $($Config.SourcePath). Every MCP server must be containerized." }
        Write-Ok "Dockerfile found in $(Split-Path $Config.SourcePath -Leaf)"
        $account = Invoke-Az 'Checking Azure login' @('account', 'show') -Json -AllowFailure
        if (-not $account) {
            if ($ni) { throw 'Not logged in to Azure. Run az login first.' }
            Write-Warn 'Not logged in to Azure, opening az login…'
            az login --only-show-errors --output none
            $account = Invoke-Az 'Checking Azure login' @('account', 'show') -Json
        }
        Write-Ok "Signed in as $($account.user.name)"

        # 2 ── Subscription ─────────────────────────────────────────────────
        Write-Section '2' 'Subscription'
        $subs = @(Invoke-Az 'Loading subscriptions' @('account', 'list', '--query', '[?state==`Enabled`].{id:id,name:name}') -Json -Quiet)
        $wantedSub = if ($SubscriptionId) { $SubscriptionId } else { $account.id }
        if ($ni) {
            $sub = $subs | Where-Object { $_.id -eq $wantedSub -or $_.name -eq $wantedSub } | Select-Object -First 1
            if (-not $sub) { throw "Subscription $wantedSub not found." }
            Write-Ok "Subscription · $($sub.name)"
        } else {
            $items = @($subs | Sort-Object name | ForEach-Object { @{ Label = $_.name; Detail = $_.id; Value = $_ } })
            $default = [Math]::Max(0, [array]::IndexOf(@($items.Value.id), $wantedSub))
            $sub = (Read-Selection -Title 'Subscription' -Items $items -Default $default).Value
        }
        if ($sub.id -ne $account.id) { Invoke-Az "Switching to $($sub.name)" @('account', 'set', '--subscription', $sub.id) | Out-Null }
        $subArgs = @('--subscription', $sub.id)

        # 3 ── Resources ────────────────────────────────────────────────────
        Write-Section '3' 'Resources'
        $groups = @(Invoke-Az 'Loading resource groups' (@('group', 'list', '--query', '[].{name:name,location:location}') + $subArgs) -Json -Quiet)
        $rgChoice = Select-Resource -Kind 'Resource group' -NonInteractive:$ni -Preferred $ResourceGroup -NewDefault 'rg-mcp-servers' `
            -Existing @($groups | Sort-Object name | ForEach-Object { @{ Label = $_.name; Detail = $_.location; Value = $_ } }) `
            -Pattern '^[\w\-\.\(\)]{1,90}$' -PatternHelp 'Use 1-90 letters, digits, -, _, . or ().' `
            -ValidateNew { param($n) if ($groups.name -contains $n) { 'That resource group already exists.' } }
        if ($rgChoice.IsNew) {
            $region = Select-Location -Default $Location -NonInteractive:$ni
            $rg = [pscustomobject]@{ name = $rgChoice.Value; location = $region }
        } else {
            $rg = $rgChoice.Value
            $region = if ($Location) { $Location } else { $rg.location }
        }

        $envs = @(Invoke-Az 'Loading Container Apps environments' (@('containerapp', 'env', 'list', '--query', '[].{name:name,resourceGroup:resourceGroup,location:location,id:id}') + $subArgs) -Json -Quiet)
        $envChoice = Select-Resource -Kind 'Container Apps environment' -NonInteractive:$ni -Preferred $Environment -NewDefault 'cae-mcp-servers' `
            -Existing @($envs | Sort-Object name | ForEach-Object { @{ Label = $_.name; Detail = "$($_.resourceGroup) · $($_.location)"; Value = $_ } }) `
            -Pattern '^[a-z][a-z0-9-]{0,30}[a-z0-9]$' -PatternHelp 'Use 2-32 lowercase letters, digits and hyphens, starting with a letter.'
        $caEnv = if ($envChoice.IsNew) {
            [pscustomobject]@{ name = $envChoice.Value; resourceGroup = $rg.name; location = $region; id = $null }
        } else { $envChoice.Value }

        $registries = @(Invoke-Az 'Loading container registries' (@('acr', 'list', '--query', '[].{name:name,resourceGroup:resourceGroup,loginServer:loginServer,admin:adminUserEnabled}') + $subArgs) -Json -Quiet)
        $suggested = 'acrmcp' + (-join ((48..57) + (97..122) | Get-Random -Count 6 | ForEach-Object { [char]$_ }))
        $acrChoice = Select-Resource -Kind 'Container registry' -NonInteractive:$ni -Preferred $Registry -NewDefault $suggested `
            -Existing @($registries | Sort-Object name | ForEach-Object { @{ Label = $_.name; Detail = $_.resourceGroup; Value = $_ } }) `
            -Pattern '^[a-zA-Z0-9]{5,50}$' -PatternHelp 'Use 5-50 letters and digits only.' `
            -ValidateNew { param($n)
                $check = Invoke-Az "Checking that $n is available" @('acr', 'check-name', '--name', $n) -Json -Quiet
                if (-not $check.nameAvailable) { "Registry name is not available: $($check.message)" }
            }
        $acr = if ($acrChoice.IsNew) {
            [pscustomobject]@{ name = $acrChoice.Value.ToLower(); resourceGroup = $rg.name; loginServer = "$($acrChoice.Value.ToLower()).azurecr.io"; admin = $true }
        } else { $acrChoice.Value }

        $apps = if ($envChoice.IsNew -or $rgChoice.IsNew) { @() } else {
            @(Invoke-Az 'Loading container apps' (@('containerapp', 'list', '--resource-group', $rg.name, '--query', '[].{name:name,env:properties.managedEnvironmentId,fqdn:properties.configuration.ingress.fqdn}') + $subArgs) -Json -Quiet |
                Where-Object { -not $caEnv.id -or $_.env -eq $caEnv.id })
        }
        $appChoice = Select-Resource -Kind 'Container app' -NonInteractive:$ni -Preferred $(if ($AppName) { $AppName } else { $Config.DefaultAppName }) -NewDefault $Config.DefaultAppName `
            -Existing @($apps | Sort-Object name | ForEach-Object { @{ Label = $_.name; Detail = "update · $($_.fqdn)"; Value = $_.name } }) `
            -Pattern '^[a-z][a-z0-9-]{0,30}[a-z0-9]$' -PatternHelp 'Use 2-32 lowercase letters, digits and hyphens, starting with a letter.' `
            -ValidateNew { param($n) if ($apps.name -contains $n) { 'That container app already exists; select it to update it.' } }
        $app = $appChoice.Value
        $existingApp = if ($appChoice.IsNew) { $null } else {
            Invoke-Az "Reading $app" (@('containerapp', 'show', '--name', $app, '--resource-group', $rg.name) + $subArgs) -Json -Quiet
        }

        # 4 ── Configuration ────────────────────────────────────────────────
        Write-Section '4' 'Configuration'
        $current = $existingApp.properties.template
        $container = if ($current) { $current.containers[0] } else { $null }
        $currentEnv = @($container.env | Where-Object { $_ })
        $settings = [ordered]@{
            Cpu         = if ($existingApp) { [string]$container.resources.cpu } else { [string]$Config.Cpu }
            Memory      = if ($existingApp) { $container.resources.memory } else { $Config.Memory }
            MinReplicas = if ($existingApp -and $null -ne $current.scale.minReplicas) { [string]$current.scale.minReplicas } elseif ($existingApp) { '0' } else { [string]$Config.MinReplicas }
            MaxReplicas = if ($existingApp -and $current.scale.maxReplicas) { [string]$current.scale.maxReplicas } else { [string]$Config.MaxReplicas }
        }
        Write-Info ("Resources: {0} vCPU · {1} · replicas {2}-{3}{4}" -f $settings.Cpu, $settings.Memory, $settings.MinReplicas, $settings.MaxReplicas, $(if ($existingApp) { ' (current values)' } else { ' (server defaults)' }))
        if (-not $ni -and -not (Read-Confirm 'Keep these resource settings?' $true)) {
            $cpuItems = @('0.25|0.5Gi', '0.5|1Gi', '0.75|1.5Gi', '1|2Gi', '1.5|3Gi', '2|4Gi') | ForEach-Object { $c, $m = $_ -split '\|'; @{ Label = "$c vCPU · $m"; Detail = ''; Value = @($c, $m) } }
            $size = (Read-Selection -Title 'CPU and memory' -Items $cpuItems -Default 1).Value
            $settings.Cpu, $settings.Memory = $size
            $settings.MinReplicas = Read-Text -Prompt 'Minimum replicas (0 = scale to zero)' -Default $settings.MinReplicas -Pattern '^\d+$' -PatternHelp 'Enter a whole number.'
            $settings.MaxReplicas = Read-Text -Prompt 'Maximum replicas' -Default $settings.MaxReplicas -Pattern '^[1-9]\d*$' -PatternHelp 'Enter a whole number of at least 1.'
        }

        $secretPlans = @()
        foreach ($secret in @($Config.Secrets)) {
            if (-not $secret) { continue }
            $hasCurrent = [bool]($currentEnv | Where-Object { $_.name -eq $secret.Name })
            $plan = Resolve-SecretValue -Secret $secret -HasCurrent $hasCurrent -NonInteractive:$ni
            $plan.Name = $secret.Name
            $secretPlans += $plan
            if ($plan.Action -eq 'keep') { Write-Ok "$($secret.Name) · keeping the current value" } else { Write-Ok "$($secret.Name) · new value will be stored as an ACA secret" }
        }

        $ingress = $existingApp.properties.configuration.ingress
        $portChange = $existingApp -and (-not $ingress -or [int]$ingress.targetPort -ne [int]$Config.Port)
        $gitSha = if (Get-Command git -ErrorAction SilentlyContinue) { git -C $Config.SourcePath rev-parse --short HEAD 2>$null } else { $null }
        $tag = (Get-Date -Format 'yyyyMMddHHmmss') + $(if ($gitSha) { "-$gitSha" } else { '' })
        $image = "$($acr.loginServer)/$($app):$tag"

        # 5 ── Review ───────────────────────────────────────────────────────
        Write-Section '5' 'Review'
        $mark = { param($isNew) if ($isNew) { Format-Text ' (new)' 'warn' } else { Format-Text ' (existing)' 'dim' } }
        $rows = [ordered]@{
            'Subscription'   = $sub.name
            'Resource group' = $rg.name + (& $mark $rgChoice.IsNew)
            'Region'         = $region
            'Environment'    = $caEnv.name + (& $mark $envChoice.IsNew)
            'Registry'       = $acr.name + (& $mark $acrChoice.IsNew)
            'Container app'  = $app + $(if ($existingApp) { Format-Text ' (update)' 'dim' } else { Format-Text ' (new)' 'warn' })
            'Image'          = $image
            'Port'           = "$($Config.Port)" + $(if ($portChange) { Format-Text " (changes from $($ingress.targetPort))" 'warn' } else { '' })
            'Resources'      = "$($settings.Cpu) vCPU · $($settings.Memory) · replicas $($settings.MinReplicas)-$($settings.MaxReplicas)"
        }
        if ($Config.EnvVars -and $Config.EnvVars.Count) { $rows['Env vars'] = ($Config.EnvVars.Keys | Sort-Object) -join ', ' }
        if ($secretPlans) { $rows['Secrets'] = ($secretPlans | ForEach-Object { "$($_.Name) ($($_.Action))" }) -join ', ' }
        Write-Panel 'Deployment plan' $rows
        Write-Host ''
        if (-not $ni -and -not (Read-Confirm 'Deploy now?' $true)) { throw [System.OperationCanceledException]::new('Deployment cancelled.') }

        # 6 ── Deploy ───────────────────────────────────────────────────────
        Write-Section '6' 'Deploy'
        if ($rgChoice.IsNew) {
            Invoke-Az "Creating resource group $($rg.name)" (@('group', 'create', '--name', $rg.name, '--location', $region, '--output', 'none') + $subArgs) | Out-Null
        }
        if ($acrChoice.IsNew) {
            Invoke-Az "Creating container registry $($acr.name)" (@('acr', 'create', '--name', $acr.name, '--resource-group', $rg.name, '--location', $region, '--sku', 'Basic', '--admin-enabled', 'true', '--output', 'none') + $subArgs) | Out-Null
        }
        if ($envChoice.IsNew) {
            $created = Invoke-Az "Creating Container Apps environment $($caEnv.name) (takes a few minutes)" (@('containerapp', 'env', 'create', '--name', $caEnv.name, '--resource-group', $rg.name, '--location', $region) + $subArgs) -Json
            $caEnv.id = $created.id
        }

        Invoke-Az "Building $($app):$tag in $($acr.name)" (@('acr', 'build', '--registry', $acr.name, '--image', "$($app):$tag", '--image', "$($app):latest", '--file', $dockerfile, $Config.SourcePath) + $subArgs) | Out-Null

        $envPairs = @(if ($Config.EnvVars) { $Config.EnvVars.GetEnumerator() | Sort-Object Key | ForEach-Object { "$($_.Key)=$($_.Value)" } })
        $secretPairs = @()
        foreach ($plan in $secretPlans | Where-Object Action -eq 'set') {
            $ref = Get-SecretRefName $plan.Name
            $secretPairs += "$ref=$($plan.Value)"
            $envPairs += "$($plan.Name)=secretref:$ref"
        }
        $scaleArgs = @('--cpu', $settings.Cpu, '--memory', $settings.Memory, '--min-replicas', $settings.MinReplicas, '--max-replicas', $settings.MaxReplicas)
        $tags = @('--tags', "mcp-server=$(Split-Path $Config.SourcePath -Leaf)", 'deployed-by=mcp-servers-standard')
        $registryAuth = if ($acr.admin) { @('--registry-server', $acr.loginServer) } else { @('--registry-server', $acr.loginServer, '--registry-identity', 'system') }

        if ($existingApp) {
            if (-not ($existingApp.properties.configuration.registries | Where-Object server -eq $acr.loginServer)) {
                $regArgs = if ($acr.admin) { @('--server', $acr.loginServer) } else { @('--server', $acr.loginServer, '--identity', 'system') }
                Invoke-Az "Connecting $app to $($acr.name)" (@('containerapp', 'registry', 'set', '--name', $app, '--resource-group', $rg.name, '--output', 'none') + $regArgs + $subArgs) | Out-Null
            }
            if ($secretPairs) {
                Invoke-Az 'Storing secrets' (@('containerapp', 'secret', 'set', '--name', $app, '--resource-group', $rg.name, '--secrets') + $secretPairs + @('--output', 'none') + $subArgs) | Out-Null
            }
            if ($portChange) {
                Invoke-Az "Setting ingress to port $($Config.Port)" (@('containerapp', 'ingress', 'enable', '--name', $app, '--resource-group', $rg.name, '--type', 'external', '--target-port', "$($Config.Port)", '--transport', 'auto', '--output', 'none') + $subArgs) | Out-Null
            }
            $updateArgs = @('containerapp', 'update', '--name', $app, '--resource-group', $rg.name, '--image', $image, '--output', 'none') + $scaleArgs + $tags + $subArgs
            if ($envPairs) { $updateArgs += @('--set-env-vars') + $envPairs }
            Invoke-Az "Updating container app $app" $updateArgs | Out-Null
        } else {
            $createArgs = @('containerapp', 'create', '--name', $app, '--resource-group', $rg.name, '--environment', $caEnv.id,
                '--image', $image, '--ingress', 'external', '--target-port', "$($Config.Port)", '--output', 'none') + $registryAuth + $scaleArgs + $tags + $subArgs
            if ($secretPairs) { $createArgs += @('--secrets') + $secretPairs }
            if ($envPairs) { $createArgs += @('--env-vars') + $envPairs }
            Invoke-Az "Creating container app $app" $createArgs | Out-Null
        }

        $final = Invoke-Az 'Reading deployment status' (@('containerapp', 'show', '--name', $app, '--resource-group', $rg.name, '--query', '{fqdn:properties.configuration.ingress.fqdn,revision:properties.latestRevisionName,state:properties.provisioningState}') + $subArgs) -Json -Quiet
        $baseUrl = "https://$($final.fqdn)"

        # 7 ── Verify ───────────────────────────────────────────────────────
        Write-Section '7' 'Verify'
        $probe = @($Config.Endpoints | Where-Object { $_.Probe }) | Select-Object -First 1
        if ($probe) {
            $url = $baseUrl + $probe.Path
            $status = $null
            $timer = [System.Diagnostics.Stopwatch]::StartNew()
            $frames = '⠋⠙⠹⠸⠼⠴⠦⠧⠇⠏'.ToCharArray(); $i = 0
            while ($timer.Elapsed.TotalSeconds -lt 120) {
                try {
                    $status = (Invoke-WebRequest -Uri $url -Method Get -SkipHttpErrorCheck -TimeoutSec 15 -ErrorAction Stop).StatusCode
                    if ($status -lt 500) { break }
                } catch { $status = $null }
                if ($script:Interactive) {
                    [Console]::Write("`r`e[2K  " + (Format-Text $frames[$i++ % $frames.Length] 'accent') + " Waiting for $($probe.Path) to respond " + (Format-Text "$([int]$timer.Elapsed.TotalSeconds)s" 'dim'))
                }
                Start-Sleep -Seconds 3
            }
            if ($script:Interactive) { [Console]::Write("`r`e[2K") }
            if ($status -and $status -lt 500) {
                Write-Ok "$($probe.Path) responded with HTTP $status (revision $($final.revision))"
            } else {
                Write-Warn "$($probe.Path) did not respond yet (last status: $(if ($status) { $status } else { 'no response' })). Check: az containerapp logs show -n $app -g $($rg.name)"
            }
        }

        # Summary ─────────────────────────────────────────────────────────
        $endpointRows = [ordered]@{}
        foreach ($ep in @($Config.Endpoints)) { $endpointRows[$ep.Label] = Format-Text ($baseUrl + $ep.Path) 'info' }
        Write-Panel (Format-Text '✔ Deployment complete' 'ok') $endpointRows

        $generated = @($secretPlans | Where-Object { $_.Generated })
        if ($generated) {
            Write-Host ''
            Write-Warn 'Generated secret values (shown once, store them safely):'
            foreach ($g in $generated) { Write-Host ('    ' + (Format-Text $g.Name 'bold') + ' = ' + (Format-Text $g.Value 'warn')) }
        }

        $mcpEndpoint = @($Config.Endpoints | Where-Object { $_.Path -eq '/mcp' }) | Select-Object -First 1
        if ($mcpEndpoint) {
            $client = [ordered]@{ type = 'http'; url = $baseUrl + $mcpEndpoint.Path }
            if ($Config.AuthHeader) { $client.headers = [ordered]@{ $Config.AuthHeader = '<your key>' } }
            Write-Host ''
            Write-Host ('  ' + (Format-Text 'MCP client config' 'bold') + (Format-Text '  (VS Code .vscode/mcp.json "servers" or Copilot CLI mcp-config.json "mcpServers")' 'dim'))
            ([ordered]@{ $app = $client } | ConvertTo-Json -Depth 4) -split "`n" | ForEach-Object { Write-Host (Format-Text "    $_" 'dim') }
        }
        Write-Host ''
        return [pscustomobject]@{ App = $app; ResourceGroup = $rg.name; Url = $baseUrl; Revision = $final.revision; Image = $image }
    } catch [System.OperationCanceledException] {
        Write-Host ''
        Write-Warn $_.Exception.Message
    } catch {
        Write-Host ''
        Write-Fail (Format-Text "Deployment failed: $($_.Exception.Message)" 'err')
        throw
    }
}

Export-ModuleMember -Function Invoke-McpDeployment
