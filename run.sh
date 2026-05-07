#!/bin/bash
# MSYS_NO_PATHCONV prevents Windows Git Bash from mangling Azure resource ID paths
export MSYS_NO_PATHCONV=1
set -euo pipefail

# --- VARIABLES ---
SUBSCRIPTION_ID="<your-subscription-id>"
WE_RG="we-rg"
BGC_RG="bgc-rg"
WE_LOCATION="westeurope"
BGC_LOCATION="belgiumcentral"

# Resource Names
LAW_NAME="law-we"
AMPLS_NAME="ampls-we"
DCE_NAME="bgc-dce-test"
DCR_NAME="we-dcr-aks-test"
AKS_NAME="bgc-aks"
AKS_RG="bgc-rg"
VNET_NAME="aks-vnet"
SUBNET_NAME="aks-subnet"         # Subnet for AKS nodes
PE_SUBNET_NAME="pe-subnet"       # Dedicated subnet for the Private Endpoint

# AKS cluster settings
AKS_NODE_COUNT=2
AKS_VM_SIZE="Standard_D2s_v3"
AKS_K8S_VERSION="1.29"

# --- 1. INITIALIZE & SET SUBSCRIPTION ---
echo "==> Setting active subscription..."
az account set --subscription "$SUBSCRIPTION_ID"

# --- 2. CREATE RESOURCE GROUPS ---
echo "==> Creating resource groups..."
az group create --name "$WE_RG"  --location "$WE_LOCATION"
az group create --name "$BGC_RG" --location "$BGC_LOCATION"

# --- 3. CREATE LOG ANALYTICS WORKSPACE (WEST EUROPE) ---
# Central repository for all logs from all regions.
echo "==> Creating Log Analytics Workspace in West Europe..."
LAW_ID=$(az monitor log-analytics workspace create \
    --resource-group "$WE_RG" \
    --workspace-name "$LAW_NAME" \
    --location "$WE_LOCATION" \
    --query id -o tsv)

# --- 4. CREATE DATA COLLECTION ENDPOINT (BELGIUM CENTRAL) ---
# Regional ingestion entry point for the Belgium AKS cluster.
# Public network access is disabled; all traffic must flow through the private endpoint.
echo "==> Creating Data Collection Endpoint in Belgium Central..."
DCE_ID=$(az monitor data-collection endpoint create \
    --name "$DCE_NAME" \
    --resource-group "$BGC_RG" \
    --location "$BGC_LOCATION" \
    --public-network-access "Disabled" \
    --query id -o tsv)

# --- 5. CREATE DATA COLLECTION RULE (WEST EUROPE) ---
# Defines what metrics/logs to collect and routes them to the LAW.
echo "==> Creating Data Collection Rule in West Europe..."
DCR_ID=$(az monitor data-collection rule create \
    --name "$DCR_NAME" \
    --resource-group "$WE_RG" \
    --location "$WE_LOCATION" \
    --kind Linux \
    --rule-file "./dcr-config.json" \
    --query id -o tsv)

# --- 6. CREATE PRIVATE LINK SCOPE / AMPLS (WEST EUROPE) ---
# Logically groups LAW and DCE under a single private connectivity boundary.
echo "==> Creating Azure Monitor Private Link Scope..."
AMPLS_ID=$(az monitor private-link-scope create \
    --name "$AMPLS_NAME" \
    --resource-group "$WE_RG" \
    --query id -o tsv)

# Link the Log Analytics Workspace to the AMPLS
echo "==> Linking LAW to AMPLS..."
az monitor private-link-scope scoped-resource create \
    --name "we-law-link" \
    --linked-resource "$LAW_ID" \
    --resource-group "$WE_RG" \
    --scope-name "$AMPLS_NAME"

# Link the Belgium DCE to the same AMPLS (cross-region scope)
echo "==> Linking DCE to AMPLS..."
az monitor private-link-scope scoped-resource create \
    --name "bgc-dce-link" \
    --linked-resource "$DCE_ID" \
    --resource-group "$WE_RG" \
    --scope-name "$AMPLS_NAME"

# --- 7. CREATE VNET & SUBNETS IN BELGIUM CENTRAL ---
echo "==> Creating VNet and subnets in Belgium Central..."
az network vnet create \
    --name "$VNET_NAME" \
    --resource-group "$BGC_RG" \
    --location "$BGC_LOCATION" \
    --address-prefix "10.0.0.0/16"

az network vnet subnet create \
    --name "$SUBNET_NAME" \
    --resource-group "$BGC_RG" \
    --vnet-name "$VNET_NAME" \
    --address-prefix "10.0.0.0/22"

# Private Endpoint requires its own subnet with private endpoint network policies disabled
az network vnet subnet create \
    --name "$PE_SUBNET_NAME" \
    --resource-group "$BGC_RG" \
    --vnet-name "$VNET_NAME" \
    --address-prefix "10.0.4.0/28" \
    --disable-private-endpoint-network-policies true

AKS_SUBNET_ID=$(az network vnet subnet show \
    --name "$SUBNET_NAME" \
    --resource-group "$BGC_RG" \
    --vnet-name "$VNET_NAME" \
    --query id -o tsv)

# --- 8. CREATE AKS CLUSTER (BELGIUM CENTRAL) ---
echo "==> Creating AKS cluster in Belgium Central..."
az aks create \
    --name "$AKS_NAME" \
    --resource-group "$BGC_RG" \
    --location "$BGC_LOCATION" \
    --kubernetes-version "$AKS_K8S_VERSION" \
    --node-count "$AKS_NODE_COUNT" \
    --node-vm-size "$AKS_VM_SIZE" \
    --vnet-subnet-id "$AKS_SUBNET_ID" \
    --network-plugin azure \
    --enable-managed-identity \
    --enable-oidc-issuer \
    --enable-workload-identity \
    --no-ssh-key \
    --generate-ssh-keys \
    --enable-addons monitoring \
    --workspace-resource-id "$LAW_ID"

AKS_RESOURCE_ID=$(az aks show \
    --name "$AKS_NAME" \
    --resource-group "$AKS_RG" \
    --query id -o tsv)

# --- 9. CREATE PRIVATE ENDPOINT (BELGIUM CENTRAL) ---
# Lands a private IP in the Belgium VNet that resolves to the AMPLS.
echo "==> Creating Private Endpoint for Azure Monitor in Belgium Central..."
PE_ID=$(az network private-endpoint create \
    --name "bgc-monitor-pe" \
    --resource-group "$BGC_RG" \
    --vnet-name "$VNET_NAME" \
    --subnet "$PE_SUBNET_NAME" \
    --private-connection-resource-id "$AMPLS_ID" \
    --group-id "azuremonitor" \
    --connection-name "bgc-to-we-connection" \
    --query id -o tsv)

# --- 10. ASSOCIATE AKS WITH DCE & DCR ---
# Tells the Azure Monitor agent on the AKS cluster where to fetch config (DCE)
# and which data collection rule governs its telemetry (DCR).
echo "==> Associating AKS with Data Collection Endpoint (Configuration Access)..."
az monitor data-collection rule association create \
    --name "configurationAccessEndpoint" \
    --resource "$AKS_RESOURCE_ID" \
    --data-collection-endpoint-id "$DCE_ID"

echo "==> Associating AKS with Data Collection Rule (Data Flow)..."
az monitor data-collection rule association create \
    --name "aks-monitoring-assoc" \
    --resource "$AKS_RESOURCE_ID" \
    --rule-id "$DCR_ID"

echo ""
echo "==> Architecture deployed successfully."
echo "    LAW:   $LAW_ID"
echo "    DCE:   $DCE_ID"
echo "    DCR:   $DCR_ID"
echo "    AMPLS: $AMPLS_ID"
echo "    AKS:   $AKS_RESOURCE_ID"
echo "    PE:    $PE_ID"