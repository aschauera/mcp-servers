<#
.SYNOPSIS
    Deploy the mcp-fetcher server to Azure Container Apps.
.DESCRIPTION
    Interactive script that lists existing Azure resources and lets you choose
    or create new ones. Builds the container image in ACR and deploys to
    Azure Container Apps.
#>
param(
    [string]$Location
)

$ErrorActionPreference = "Stop"
Set-StrictMode -Version Latest

function Select-OrCreate {
    param(
        [string]$ResourceType,
        [string[]]$Existing
    )
    Write-Host "`n--- $ResourceType ---" -ForegroundColor Cyan
    $options = @("[new] Create a new $ResourceType") + $Existing
    for ($i = 0; $i -lt $options.Count; $i++) {
        Write-Host "  [$i] $($options[$i])"
    }
    do {
        $choice = Read-Host "Select $ResourceType (0-$($options.Count - 1))"
    } while (-not ($choice -match '^\d+$' -and [int]$choice -ge 0 -and [int]$choice -lt $options.Count))

    if ([int]$choice -eq 0) {
        $name = Read-Host "Enter name for new $ResourceType"
        return @{ Name = $name; IsNew = $true }
    }
    return @{ Name = $Existing[[int]$choice - 1]; IsNew = $false }
}

# Verify Azure CLI is available
if (-not (Get-Command az -ErrorAction SilentlyContinue)) {
    Write-Error "Azure CLI (az) is not installed or not in PATH."
    exit 1
}

# Ensure logged in
$account = az account show 2>$null | ConvertFrom-Json
if (-not $account) {
    Write-Host "Not logged in to Azure. Running 'az login'..." -ForegroundColor Yellow
    az login
}
Write-Host "Using subscription: $($account.name) ($($account.id))" -ForegroundColor Green

# Select location
if (-not $Location) {
    Write-Host "`n--- Location ---" -ForegroundColor Cyan
    Write-Host "Common locations: westus, eastus, westeurope, northeurope"
    $Location = Read-Host "Enter Azure location"
}

# Select Resource Group
$resourceGroups = az group list --query "[].name" -o tsv | Sort-Object
$rgResult = Select-OrCreate -ResourceType "Resource Group" -Existing $resourceGroups
$rgName = $rgResult.Name
if ($rgResult.IsNew) {
    Write-Host "Creating resource group '$rgName' in '$Location'..." -ForegroundColor Yellow
    az group create --name $rgName --location $Location -o none
}

# Select Container Apps Environment
$environments = az containerapp env list --resource-group $rgName --query "[].name" -o tsv 2>$null | Sort-Object
if (-not $environments) { $environments = @() }
$envResult = Select-OrCreate -ResourceType "Container Apps Environment" -Existing $environments
$envName = $envResult.Name
if ($envResult.IsNew) {
    Write-Host "Creating Container Apps environment '$envName'..." -ForegroundColor Yellow
    az containerapp env create --name $envName --resource-group $rgName --location $Location -o none
}

# Select Azure Container Registry
$registries = az acr list --query "[].name" -o tsv 2>$null | Sort-Object
if (-not $registries) { $registries = @() }
$acrResult = Select-OrCreate -ResourceType "Container Registry" -Existing $registries
$acrName = $acrResult.Name
if ($acrResult.IsNew) {
    Write-Host "Creating Azure Container Registry '$acrName'..." -ForegroundColor Yellow
    az acr create --name $acrName --resource-group $rgName --location $Location --sku Basic --admin-enabled true -o none
}

# Container App name
Write-Host "`n--- Container App ---" -ForegroundColor Cyan
$existingApps = az containerapp list --resource-group $rgName --query "[].name" -o tsv 2>$null | Sort-Object
if ($existingApps) {
    $appResult = Select-OrCreate -ResourceType "Container App" -Existing $existingApps
    $appName = $appResult.Name
} else {
    $appName = Read-Host "Enter name for the Container App (default: mcp-fetcher)"
    if (-not $appName) { $appName = "mcp-fetcher" }
}

# Configuration
Write-Host "`n--- Configuration ---" -ForegroundColor Cyan
$port = Read-Host "Enter PORT (default: 3000)"
if (-not $port) { $port = "3000" }

Write-Host "`nNote: Playwright/Chromium requires higher resource limits." -ForegroundColor Yellow
$cpu = Read-Host "CPU cores (default: 1.0)"
if (-not $cpu) { $cpu = "1.0" }
$memory = Read-Host "Memory in Gi (default: 2.0)"
if (-not $memory) { $memory = "2.0" }

# Build and deploy
Write-Host "`nDeploying mcp-fetcher to Azure Container Apps..." -ForegroundColor Green
Write-Host "  Resource Group: $rgName"
Write-Host "  Environment:    $envName"
Write-Host "  Registry:       $acrName"
Write-Host "  App Name:       $appName"
Write-Host "  Location:       $Location"
Write-Host "  Port:           $port"
Write-Host "  CPU/Memory:     $cpu cores / ${memory}Gi"
Write-Host ""

$scriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
Push-Location $scriptDir

$imageName = "$acrName.azurecr.io/${appName}:latest"

# Build image in ACR
Write-Host "Building container image in ACR..." -ForegroundColor Yellow
az acr build --registry $acrName --image "${appName}:latest" --file Dockerfile .

if ($LASTEXITCODE -ne 0) {
    Pop-Location
    Write-Error "Container image build failed."
    exit 1
}

# Deploy or update the container app
$existingApp = az containerapp show --name $appName --resource-group $rgName 2>$null
if ($existingApp) {
    Write-Host "Updating existing container app..." -ForegroundColor Yellow
    az containerapp update `
        --name $appName `
        --resource-group $rgName `
        --image $imageName `
        --set-env-vars "NODE_ENV=production" `
        --cpu $cpu `
        --memory "${memory}Gi"
} else {
    Write-Host "Creating new container app..." -ForegroundColor Yellow
    az containerapp create `
        --name $appName `
        --resource-group $rgName `
        --environment $envName `
        --image $imageName `
        --registry-server "$acrName.azurecr.io" `
        --target-port $port `
        --ingress external `
        --cpu $cpu `
        --memory "${memory}Gi" `
        --min-replicas 0 `
        --max-replicas 3 `
        --set-env-vars "NODE_ENV=production"
}

Pop-Location

if ($LASTEXITCODE -eq 0) {
    $fqdn = az containerapp show --name $appName --resource-group $rgName --query "properties.configuration.ingress.fqdn" -o tsv
    Write-Host "`nDeployment successful!" -ForegroundColor Green
    Write-Host "MCP endpoint (Streamable HTTP): https://$fqdn/mcp" -ForegroundColor Cyan
    Write-Host "MCP endpoint (SSE):             https://$fqdn/sse" -ForegroundColor Cyan
} else {
    Write-Error "Deployment failed. Try running: az upgrade && az extension add -n containerapp --upgrade"
}
