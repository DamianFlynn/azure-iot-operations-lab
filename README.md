# Azure IoT Operations lab

This is the reference code for the **Azure IoT Operations at the edge** blog series on [damianflynn.com](https://damianflynn.com). It builds the lab the posts are written from:

1. An Ubuntu 24.04 "edge server" made manageable from Azure without opening a port (Azure Arc).
2. K3s on it, Arc-enabled as a Kubernetes cluster.
3. Azure IoT Operations (Standard) with secure settings.
4. The later parts, as the series goes on.

> **This is a lab, not a product.** It is sized, secured and priced for one person learning on their own subscription. In particular:
>
> - The "edge server" is an **Azure VM in Azure Arc *evaluation* mode**. Its guest agent is disabled and the Azure metadata endpoint is blocked for the host and its pods. That is supported for evaluation only, so never do it to a production VM. On a real edge server (a box in a cabinet, an industrial PC, a VM on your own hypervisor) you skip `scripts/vm/arc-eval-prep.sh` and `scripts/vm/block-pod-imds.sh` and install the agent directly.
> - It costs money while it exists. See the cost notes in the posts, and tear it down with `docs/teardown.md`.

## What you must change before using it

| What | Where |
|---|---|
| Your subscription and tenant | Copy `lab.env.example` to `lab.env` (git-ignored) and fill it in. Every script refuses to run unless the Azure CLI is on exactly that subscription, in its home tenant (`assert_lab_subscription`). |
| Region and names | `northeurope` and the `rg-iot-lab-ne`, `vm-iot-lab-ne-edge01`, `edge01`, `k3s-iot-lab-edge01`, `aio-iot-lab-ne` names are defaults in the Bicep parameters and `scripts/lib.sh`. Azure IoT Operations is only available in some regions; check its support page. |
| Budget | `infra/landing-zone/main.bicep`: the amount is in your subscription's billing currency. Alerts go to the subscription's Owners (a role, not an address). |
| Your SSH key and IP | `LAB_SSH_SOURCE_IP` (your public IP, for the first build only) and `~/.ssh/iot-lab_ed25519` (`ssh-keygen -t ed25519 -f ~/.ssh/iot-lab_ed25519`). |
| VM size | `Standard_D8s_v5` or `Standard_D8as_v5`. Check your quota first: `az vm list-usage -l <region>`. |
| CI | `infra/ci/main.bicep` takes your `owner/repo`; see `docs/ci.md`. |

## Layout

| Path | What |
|---|---|
| `infra/landing-zone/` | Subscription scope: resource group + tags, subscription budget |
| `infra/lab/main.bicep` | Private VNet, NSG (SSH rule optional), public IP (outbound path), the VM with nightly auto-shutdown, Key Vault (RBAC), Log Analytics (1 GB/day cap) |
| `infra/lab/arc-onboarding.bicep` | Entra app + service principal (Microsoft Graph Bicep) with *Azure Connected Machine Onboarding* on the resource group only |
| `infra/lab/arc-ssh.bicep` | SSH over Arc (connectivity endpoint + service configuration), Entra ID SSH login extension and role |
| `infra/monitoring/` | Azure Monitor agent on the Arc server (as an Arc extension), its data collection rule, an Azure Monitor workspace and Managed Grafana |
| `infra/aio/` | Azure IoT Operations dependencies: schema-registry storage, schema registry, Device Registry namespace, two user-assigned identities |
| `infra/ci/` | The GitHub Actions identity: a managed identity with federated credentials, least-privilege roles |
| `scripts/` | Operator scripts (`deploy.sh <layer>` runs what-if, then create); `scripts/vm/` runs on the VM |
| `docs/cli-only-steps.md` | Every step that is not Bicep, and why (Azure CLI or shell, with the evidence) |
| `docs/ci.md`, `docs/teardown.md` | CI design and teardown |

Pinned versions:

- **AVM modules:** resource-group 0.4.4, consumption/budget 0.3.8, network-security-group 0.5.4, virtual-network 0.10.2, public-ip-address 0.13.0, virtual-machine 0.23.0, key-vault/vault 0.15.0, operational-insights/workspace 0.16.2, insights/data-collection-rule 0.11.0, storage-account 0.33.4, user-assigned-identity 0.6.0.
- **Other:** Microsoft Graph Bicep extension 1.0.0, K3s channel `v1.36`, Azure IoT Operations 1.5.x (CLI extension `azure-iot-ops` 2.11.2).

## Order of a full build

```bash
cp lab.env.example lab.env && $EDITOR lab.env
scripts/register-providers.sh                          # once per subscription
scripts/deploy.sh landing-zone                         # what-if, then create
LAB_SSH_SOURCE_IP=<your-ip> scripts/deploy.sh lab      # first build only: SSH open to one IP
# part 1 - Arc-enabled server (evaluation mode)
VMSSH="ssh -i ~/.ssh/iot-lab_ed25519 labadmin@<vm-public-ip>"
$VMSSH "bash -s" < scripts/vm/arc-eval-prep.sh
VMSSH="$VMSSH" scripts/arc-onboard-server.sh
scripts/deploy.sh arc-ssh                              # SSH over Arc
scripts/deploy.sh lab                                  # SSH rule removed: az ssh arc from here on
scripts/deploy.sh monitoring
# part 2 - K3s + Arc-enabled Kubernetes
scripts/arcssh.sh "bash -s" < scripts/vm/k3s-install.sh
scripts/arcssh.sh "bash -s" < scripts/vm/block-pod-imds.sh   # lab only
scripts/connect-cluster.sh
# part 3 - Azure IoT Operations (Standard)
scripts/deploy.sh aio-deps
scripts/aio-deploy.sh                                  # needs kubectl through: scripts/arcssh.sh -N -L 16443:127.0.0.1:6443
scripts/cost.sh                                        # at the start and end of every session
```

## Licence

MIT. See `LICENSE`. No warranty; you pay for what you deploy.
