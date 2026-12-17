#Requires -Version 7.2
<#
.SYNOPSIS
    Deploy the PDF Tools MCP server to Azure Container Apps (repo standard).
.DESCRIPTION
    Prompts for subscription, resource group, Container Apps environment,
    container registry and container app (existing or new), builds the image
    in ACR and deploys it. See ../../DEPLOYMENT.md.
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
    Name           = 'PDF Tools MCP'
    SourcePath     = $PSScriptRoot
    DefaultAppName = 'mcp-pdf-tools'
    Port           = 8000
    Cpu            = 0.5
    Memory         = '1Gi'
    MinReplicas    = 0
    MaxReplicas    = 3
    EnvVars        = @{ PORT = '8000' }
    Secrets        = @()
    Endpoints      = @(
        @{ Label = 'Streamable HTTP'; Path = '/mcp'; Probe = $true }
        @{ Label = 'Web UI'; Path = '/' }
    )
}

Invoke-McpDeployment -Config $config @PSBoundParameters
