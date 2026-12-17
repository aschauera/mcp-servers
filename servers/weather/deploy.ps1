#Requires -Version 7.2
<#
.SYNOPSIS
    Deploy the Weather MCP server to Azure Container Apps (repo standard).
.DESCRIPTION
    Prompts for subscription, resource group, Container Apps environment,
    container registry and container app (existing or new), builds the image
    in ACR and deploys it. See ../../DEPLOYMENT.md.
.EXAMPLE
    ./deploy.ps1
.EXAMPLE
    ./deploy.ps1 -ResourceGroup mcpservers -Environment mcp -Registry myacr -AppName aschi-weather-mcp -NonInteractive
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
    Name           = 'Weather MCP'
    SourcePath     = $PSScriptRoot
    DefaultAppName = 'mcp-weather'
    Port           = 8000
    Cpu            = 0.5
    Memory         = '1Gi'
    MinReplicas    = 0
    MaxReplicas    = 3
    EnvVars        = @{}
    Secrets        = @(
        @{ Name = 'API_KEYS'; Description = 'comma-separated keys accepted in the x-api-key header'; Generate = $true }
    )
    AuthHeader     = 'x-api-key'
    Endpoints      = @(
        @{ Label = 'Streamable HTTP'; Path = '/mcp'; Probe = $true }
        @{ Label = 'SSE'; Path = '/sse' }
    )
}

Invoke-McpDeployment -Config $config @PSBoundParameters
