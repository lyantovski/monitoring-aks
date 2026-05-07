# Cross-Region AKS Monitoring with Azure Monitor Private Link

This folder contains the provisioning script and DCR configuration for a **cross-region Azure Monitor architecture** where an AKS cluster in **Belgium Central** sends telemetry to a Log Analytics Workspace in **West Europe** over a private network — with no public endpoints exposed.

## Architecture Overview

```
┌──────────────────────────────────────┐      ┌────────────────────────────────────────────┐
│          West Europe (we-rg)         │      │         Belgium Central (bgc-rg)            │
│                                      │      │                                              │
│  ┌──────────────────────────────┐    │      │  ┌─────────────────────────────────────┐    │
│  │   ampls-we (AMPLS)           │◄───┼──────┼──│  bgc-monitor-pe (Private Endpoint)  │    │
│  │  ┌────────────┐              │    │      │  └─────────────────────────────────────┘    │
│  │  │ we-law-link│              │    │      │                                              │
│  │  │ bgc-dce-link│             │    │      │  ┌─────────────────────────────────────┐    │
│  │  └────────────┘              │    │      │  │  bgc-dce-test (DCE)                 │◄───┼──┐
│  └──────────────────────────────┘    │      │  │  public-network-access: Disabled    │    │  │
│            │                         │      │  └─────────────────────────────────────┘    │  │
│            │ scope link              │      │                     ▲                        │  │
│            ▼                         │      │                     │ configurationAccess    │  │
│  ┌──────────────────────────────┐    │      │  ┌─────────────────────────────────────┐    │  │
│  │   law-we                     │◄───┼──────┼──│  bgc-aks (AKS Cluster)              │    │  │
│  │   (Log Analytics Workspace)  │    │      │  │  Azure Monitor Agent (AMA)          │────┼──┘
│  └──────────────────────────────┘    │      │  └─────────────────────────────────────┘    │
│            ▲                         │      │            │ aks-monitoring-assoc            │
│            │ sends data to           │      └────────────┼───────────────────────────────┘
│  ┌──────────────────────────────┐    │                   │
│  │   we-dcr-aks-test (DCR)      │◄───────────────────────┘
│  │   (Data Collection Rule)     │
│  └──────────────────────────────┘
└──────────────────────────────────────┘
```

### How Data Flows

1. The **Azure Monitor Agent (AMA)** running on `bgc-aks` contacts `bgc-dce-test` (the regional DCE) for its configuration — this resolves over the private endpoint in the same VNet.
2. AMA follows the `we-dcr-aks-test` **Data Collection Rule** to know what metrics and logs to collect.
3. Collected telemetry is sent to `law-we` (Log Analytics Workspace in West Europe), routed privately via the AMPLS and private endpoint — no traffic leaves the Microsoft backbone.

---

## Prerequisites

| Requirement | Notes |
|---|---|
| Azure CLI ≥ 2.57 | `az version` |
| `aks-preview` extension | `az extension add --name aks-preview` |
| Contributor role on the target subscription | Or scoped to the two resource groups |
| `dcr-config.json` present in this directory | See [DCR Configuration](#dcr-configuration) |

---

## Quick Start

### 1. Clone and configure

```bash
git clone <this-repo>
cd customers/nuvei-dce-dcr
```

Edit `run.sh` and set your values at the top:

```bash
SUBSCRIPTION_ID="<your-subscription-id>"   # az account show --query id -o tsv
```

All other variable defaults can be left as-is or customised:

| Variable | Default | Description |
|---|---|---|
| `WE_RG` | `we-rg` | Resource group for LAW, AMPLS, DCR (West Europe) |
| `BGC_RG` | `bgc-rg` | Resource group for AKS, DCE, PE (Belgium Central) |
| `LAW_NAME` | `law-we` | Log Analytics Workspace name |
| `AMPLS_NAME` | `ampls-we` | Azure Monitor Private Link Scope name |
| `DCE_NAME` | `bgc-dce-test` | Data Collection Endpoint name |
| `DCR_NAME` | `we-dcr-aks-test` | Data Collection Rule name |
| `AKS_NAME` | `bgc-aks` | AKS cluster name |
| `VNET_NAME` | `aks-vnet` | VNet name in Belgium Central |
| `SUBNET_NAME` | `aks-subnet` | AKS node subnet (CIDR `10.0.0.0/22`) |
| `PE_SUBNET_NAME` | `pe-subnet` | Private Endpoint subnet (CIDR `10.0.4.0/28`) |
| `AKS_NODE_COUNT` | `2` | Initial node count |
| `AKS_VM_SIZE` | `Standard_D2s_v3` | Node VM size |
| `AKS_K8S_VERSION` | `1.29` | Kubernetes version |

### 2. Provide the DCR config file

The script references `./dcr-config.json`. A minimal example for Container Insights:

```json
{
  "dataSources": {
    "extensions": [
      {
        "streams": ["Microsoft-ContainerInsights-Group-Default"],
        "extensionName": "ContainerInsights",
        "name": "ContainerInsightsExtension"
      }
    ]
  },
  "destinations": {
    "logAnalytics": [
      {
        "workspaceResourceId": "<LAW_RESOURCE_ID>",
        "name": "law-destination"
      }
    ]
  },
  "dataFlows": [
    {
      "streams": ["Microsoft-ContainerInsights-Group-Default"],
      "destinations": ["law-destination"]
    }
  ]
}
```

> **Tip:** The `workspaceResourceId` in this file is populated at DCR creation time. For a fully dynamic approach, generate the file after step 3 (LAW creation) using the `$LAW_ID` variable, or use Container Insights managed mode which handles the DCR automatically.

### 3. Run on Linux/macOS

```bash
chmod +x run.sh
./run.sh
```

### 4. Run on Windows (Git Bash)

The script sets `MSYS_NO_PATHCONV=1` automatically to prevent Git Bash from mangling Azure resource ID paths. Run directly in Git Bash:

```bash
./run.sh
```

If you are running individual commands from PowerShell, wrap them with:

```powershell
bash -c "MSYS_NO_PATHCONV=1 az <command> --param 'value'"
```

---

## What Gets Created

### West Europe (`we-rg`)

| Resource | Type | Purpose |
|---|---|---|
| `law-we` | Log Analytics Workspace | Central log store for all AKS telemetry |
| `we-dcr-aks-test` | Data Collection Rule | Defines collected streams and routes to LAW |
| `ampls-we` | Azure Monitor Private Link Scope | Private connectivity boundary for LAW and DCE |

### Belgium Central (`bgc-rg`)

| Resource | Type | Purpose |
|---|---|---|
| `aks-vnet` | Virtual Network | VNet hosting AKS and private endpoint |
| `aks-subnet` | Subnet (`10.0.0.0/22`) | AKS node subnet |
| `pe-subnet` | Subnet (`10.0.4.0/28`) | Dedicated subnet for private endpoint |
| `bgc-aks` | AKS Cluster | Workload cluster; AMA enabled at creation |
| `bgc-dce-test` | Data Collection Endpoint | Regional ingestion entry point (public access disabled) |
| `bgc-monitor-pe` | Private Endpoint | Connects Belgium VNet to the AMPLS in West Europe |

### AMPLS Scoped Resources (links)

| Link Name | Linked Resource |
|---|---|
| `we-law-link` | `law-we` (Log Analytics Workspace) |
| `bgc-dce-link` | `bgc-dce-test` (Data Collection Endpoint) |

### AKS Associations

| Association Name | Type | Links |
|---|---|---|
| `configurationAccessEndpoint` | DCE association | `bgc-aks` ↔ `bgc-dce-test` |
| `aks-monitoring-assoc` | DCR association | `bgc-aks` ↔ `we-dcr-aks-test` |

---

## DCR Configuration

See `dcr-config.json` for the Data Collection Rule payload passed to `az monitor data-collection rule create`. The file must be present in this directory before running the script.

The DCR configures the **Container Insights** extension stream (`Microsoft-ContainerInsights-Group-Default`) and directs it to the Log Analytics Workspace destination. Adjust the streams array to add additional data sources (e.g. Syslog, custom logs).

---

## DNS Considerations

When the private endpoint is created, Azure automatically registers DNS entries in the **privatelink** DNS zones. For the private endpoint to resolve correctly from within the Belgium VNet you need one of the following:

- **Azure Private DNS Zones** (recommended): Link the following zones to `aks-vnet`:
  - `privatelink.monitor.azure.com`
  - `privatelink.oms.opinsights.azure.com`
  - `privatelink.ods.opinsights.azure.com`
  - `privatelink.agentsvc.azure-automation.net`
  - `privatelink.blob.core.windows.net`

- **Custom DNS server**: Forward the above zones to `168.63.129.16` (Azure DNS).

Without correct DNS resolution, the AMA on the AKS nodes will not be able to reach the DCE or LAW over the private path.

---

## Clean Up

To remove all resources created by this script:

```bash
az group delete --name we-rg  --yes --no-wait
az group delete --name bgc-rg --yes --no-wait
```

---

## Files

```
.
├── run.sh                          # Full provisioning script
├── dcr-config.json                 # Data Collection Rule definition
├── nuvei-monitoring-architecture.excalidraw  # Architecture diagram
└── README.md                       # This file
```
