<#
.SYNOPSIS
    Register an MCP server with Microsoft Agent 365 using the a365 CLI.
.DESCRIPTION
    Interactive script that collects server details, authentication configuration,
    and tool definitions, then registers the MCP server with Agent 365 for admin
    review and approval.

    Supports all authentication types: NoAuth, APIKey (Header/Query), ExternalOAuth, EntraOAuth.

    Prerequisites:
    - Agent 365 CLI (a365) version 1.1.165-preview or greater
    - Agent 365 service principal provisioned in your tenant (appId: ea9ffc3e-8a23-4a7d-836d-234d7c7565c1)
    - A publicly accessible MCP server endpoint
#>

$ErrorActionPreference = "Stop"
Set-StrictMode -Version Latest

# Verify a365 CLI is available
if (-not (Get-Command a365 -ErrorAction SilentlyContinue)) {
    Write-Error "Agent 365 CLI (a365) is not installed or not in PATH.`nInstall it from: https://learn.microsoft.com/en-us/microsoft-agent-365/developer/agent-365-cli#install-the-agent-365-cli"
    exit 1
}

# Check minimum version
$versionOutput = a365 --version 2>$null
Write-Host "Agent 365 CLI version: $versionOutput" -ForegroundColor Green

Write-Host "`n=== Register MCP Server with Agent 365 ===" -ForegroundColor Cyan
Write-Host "This will register your MCP server for admin review in the Microsoft 365 admin center.`n"

# --- Server details ---
Write-Host "--- Server Details ---" -ForegroundColor Cyan
$serverName = Read-Host "Server name (e.g., ext_MyServer)"
$serverUrl = Read-Host "Server URL (publicly accessible MCP endpoint, e.g., https://myserver.azurecontainerapps.io/mcp)"
$publisher = Read-Host "Publisher name (e.g., your organization name)"
$description = Read-Host "Description"

# --- Authentication type ---
Write-Host "`n--- Authentication ---" -ForegroundColor Cyan
Write-Host "  [0] NoAuth"
Write-Host "  [1] APIKey (Header)"
Write-Host "  [2] APIKey (Query)"
Write-Host "  [3] ExternalOAuth"
Write-Host "  [4] EntraOAuth"
do {
    $authChoice = Read-Host "Select authentication type (0-4)"
} while ($authChoice -notmatch '^[0-4]$')

$authType = switch ($authChoice) {
    "0" { "NoAuth" }
    "1" { "APIKey" }
    "2" { "APIKey" }
    "3" { "ExternalOAuth" }
    "4" { "EntraOAuth" }
}

# Collect auth-specific parameters
$authParams = @()
$jsonAuth = @{}

switch ($authChoice) {
    "1" {
        $apiKeyName = Read-Host "API key header name (default: X-API-Key)"
        if (-not $apiKeyName) { $apiKeyName = "X-API-Key" }
        $authParams = @("--api-key-location", "Header", "--api-key-name", $apiKeyName)
        $jsonAuth = @{ location = "Header"; name = $apiKeyName }
    }
    "2" {
        $apiKeyName = Read-Host "API key query parameter name (default: apiKey)"
        if (-not $apiKeyName) { $apiKeyName = "apiKey" }
        $authParams = @("--api-key-location", "Query", "--api-key-name", $apiKeyName)
        $jsonAuth = @{ location = "Query"; name = $apiKeyName }
    }
    "3" {
        $idpAuthUrl = Read-Host "IDP Authorization URL"
        $idpTokenUrl = Read-Host "IDP Token URL"
        $idpScopes = Read-Host "IDP Scopes (space-separated)"
        $idpClientId = Read-Host "IDP Client ID"
        $idpClientSecret = Read-Host "IDP Client Secret" 
        $remoteScopes = Read-Host "Remote scopes (e.g., https://api.example.com/.default)"
        $authParams = @(
            "--idp-authorization-url", $idpAuthUrl,
            "--idp-token-url", $idpTokenUrl,
            "--idp-scopes", $idpScopes,
            "--idp-client-id", $idpClientId,
            "--idp-client-secret", $idpClientSecret,
            "--remote-scopes", $remoteScopes
        )
        $jsonAuth = @{
            authorizationUrl = $idpAuthUrl
            tokenUrl = $idpTokenUrl
            scopes = $idpScopes
            clientId = $idpClientId
            clientSecret = $idpClientSecret
        }
    }
    "4" {
        $remoteScopes = Read-Host "Remote scopes (e.g., api://my-app/.default)"
        $authParams = @("--remote-scopes", $remoteScopes)
    }
}

# --- Tools ---
Write-Host "`n--- Tools ---" -ForegroundColor Cyan
Write-Host "Enter the tools your MCP server exposes. Press Enter with an empty name to finish."

$tools = @()
$toolNames = @()
$toolIndex = 1
while ($true) {
    $toolName = Read-Host "Tool $toolIndex name (empty to finish)"
    if (-not $toolName) { break }
    $toolDesc = Read-Host "Tool $toolIndex description"
    $tools += @{ name = $toolName; description = $toolDesc }
    $toolNames += $toolName
    $toolIndex++
}

if ($tools.Count -eq 0) {
    Write-Error "At least one tool must be specified."
    exit 1
}

$toolsCommaSeparated = $toolNames -join ","

# --- Registration method ---
Write-Host "`n--- Registration Method ---" -ForegroundColor Cyan
Write-Host "  [0] CLI command (direct)"
Write-Host "  [1] JSON file (generates file and registers)"
do {
    $methodChoice = Read-Host "Select method (0-1)"
} while ($methodChoice -notmatch '^[0-1]$')

if ($methodChoice -eq "1") {
    # Build JSON registration file
    $registration = @{
        serverName = $serverName
        serverUrl = $serverUrl
        authType = $authType
        description = $description
        publisherName = $publisher
        tools = $tools
        remoteScopes = if ($authChoice -in "3","4") { $remoteScopes } else { $null }
        externalOAuth = if ($authChoice -eq "3") { $jsonAuth } else { $null }
        apiKey = if ($authChoice -in "1","2") { $jsonAuth } else { $null }
    }

    $jsonPath = Join-Path (Split-Path -Parent $MyInvocation.MyCommand.Path) "mcp-registration.json"
    $registration | ConvertTo-Json -Depth 4 | Set-Content -Path $jsonPath -Encoding UTF8
    Write-Host "`nGenerated registration file: $jsonPath" -ForegroundColor Green

    Write-Host "`nRegistering MCP server via JSON file..." -ForegroundColor Yellow
    a365 develop-mcp register-external-mcp-server -f $jsonPath
} else {
    # Direct CLI registration
    Write-Host "`nRegistering MCP server via CLI..." -ForegroundColor Yellow

    $cmdArgs = @(
        "develop-mcp", "register-external-mcp-server",
        "--server-name", $serverName,
        "--server-url", $serverUrl,
        "--publisher", $publisher,
        "--description", $description,
        "--auth-type", $authType,
        "--tools", $toolsCommaSeparated
    ) + $authParams

    & a365 @cmdArgs
}

if ($LASTEXITCODE -eq 0) {
    Write-Host "`nRegistration submitted successfully!" -ForegroundColor Green
    Write-Host "Next steps:" -ForegroundColor Cyan
    Write-Host "  1. An IT admin must review and approve the server in the Microsoft 365 admin center"
    Write-Host "     (Agents > Tools > Requests tab)"
    Write-Host "  2. Admin grants Microsoft Entra permissions"
    Write-Host "  3. Server becomes available in Copilot Studio, VS Code, Claude Code, and GitHub Copilot CLI"
    Write-Host "  Note: It can take up to 30 minutes for the server to appear after approval."
} else {
    Write-Error "Registration failed. Check the error output above."
}
