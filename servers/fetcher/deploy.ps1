#Requires -Version 7.2
<#
.SYNOPSIS
    Deploy the Fetcher MCP server to Azure Container Apps (repo standard).
.DESCRIPTION
    Prompts for subscription, resource group, Container Apps environment,
    container registry and container app (existing or new), builds the image
    in ACR and deploys it. Playwright/Chromium needs more CPU and memory than
    the other servers. See ../../DEPLOYMENT.md.
.EXAMPLE
    ./deploy.ps1
#>
[CmdletBinding()]
param(
    [string]$SubscriptionId,
    [string]$Location,
    [string]$ResourceGroup,
    [string]$Environment,
    [string]$Registry,
    [string]$AppName,
    [switch]$NonInteractive
)

Import-Module (Join-Path $PSScriptRoot '..' '..' 'deploy' 'AcaDeploy.psm1') -Force

$config = @{
    Name           = 'Fetcher MCP'
    SourcePath     = $PSScriptRoot
    DefaultAppName = 'mcp-fetcher'
    Port           = 3000
    Cpu            = 1
    Memory         = '2Gi'
    MinReplicas    = 0
    MaxReplicas    = 3
    EnvVars        = @{ NODE_ENV = 'production' }
    Secrets        = @()
    Endpoints      = @(
        @{ Label = 'Streamable HTTP'; Path = '/mcp'; Probe = $true }
        @{ Label = 'SSE'; Path = '/sse' }
    )
}

Invoke-McpDeployment -Config $config @PSBoundParameters
