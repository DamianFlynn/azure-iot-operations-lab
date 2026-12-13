# CI: GitHub Actions with OIDC

The workflow `.github/workflows/lab-infra.yml`:

- **every PR and push:** Bicep build and lint;
- **PRs from this repository, and pushes to main:** what-if for every layer;
- **main only:** deploy (landing zone, lab, arc-ssh, monitoring, AIO dependencies, registry, external broker listener). arc-ssh and monitoring run only while the Arc server is `Connected`, the broker listener only while the cluster is; Managed Grafana is never deployed by CI.

What it doesn't do:

- **The Azure CLI steps** (Arc onboarding, K3s, `az connectedk8s`, `az iot ops init/create`): they need the cluster, or a sign-in on the edge server. See `cli-only-steps.md`.
- **The Arc onboarding app.** Creating Entra applications from CI needs a tenant-wide Graph permission, so CI deploys with `deployArcOnboardingIdentity=false`.

## Identity: a user-assigned managed identity, not an app registration

`infra/ci/main.bicep` (subscription scope, deployed once by an Owner, never by CI) creates:

- **`id-iot-lab-github-ci`** in the lab resource group. No client secret exists to leak.
- **Two federated credentials** (issuer `https://token.actions.githubusercontent.com`, audience `api://AzureADTokenExchange`):
  - `repo:<owner>@<ownerId>/<repo>@<repoId>:ref:refs/heads/main`
  - `repo:<owner>@<ownerId>/<repo>@<repoId>:pull_request`

  **The subject format matters.** GitHub issued this repository's tokens with **immutable numeric ids** in the subject, not the classic `repo:<owner>/<repo>:...` form many docs still show. The first run failed with `AADSTS700213: No matching federated identity record found for presented assertion subject 'repo:<owner>@<ownerId>/<repo>@<repoId>:ref:refs/heads/main'`. Pass `githubOwnerId` and `githubRepositoryId` (from `gh api users/<owner> --jq .id` and `gh api repos/<owner>/<repo> --jq .id`). Leave them empty for a repository that still gets classic subjects.

  GitHub issues no OIDC token to workflows from forks, so fork PRs only build.
- **Roles, the least the layers need:**

  | Scope | Role | Why |
  |---|---|---|
  | Subscription | custom **IoT lab subscription deployer** (`Microsoft.Resources/deployments/*`, read subscription and resource groups) | Run the subscription-scope landing-zone deployment and its what-if |
  | Subscription | **Cost Management Contributor** | The subscription budget (`Microsoft.Consumption/budgets`) |
  | `rg-iot-lab-ne` | **Contributor** | Everything in the lab, including the tags on the existing resource group |
  | `rg-iot-lab-ne` | **Role Based Access Control Administrator**, *conditioned* to nine role definitions | The lab templates assign Key Vault Secrets Officer, Azure Connected Machine Onboarding, Virtual Machine Administrator Login, Grafana Admin, Monitoring Data Reader, Monitoring Reader, Storage Blob Data Contributor, AcrPull and IoT Hub Data Contributor. The condition lets CI assign or remove those and nothing else. |

  **Not granted:** Owner, User Access Administrator, or `/register/action` (providers are registered once by `scripts/register-providers.sh`).

```bash
P="githubRepository=<owner>/<repo> githubOwnerId=$(gh api users/<owner> --jq .id) githubRepositoryId=$(gh api repos/<owner>/<repo> --jq .id)"
az deployment sub what-if -l northeurope -f infra/ci/main.bicep -p $P
az deployment sub create  -l northeurope -f infra/ci/main.bicep -p $P
```

## Repository settings

**Secrets** (secrets rather than variables, so the values are masked in public logs):

- `AZURE_CLIENT_ID`: the managed identity's client id
- `AZURE_TENANT_ID`
- `AZURE_SUBSCRIPTION_ID`
- `OPERATOR_PRINCIPAL_ID`: the object id of the person who gets Key Vault, Grafana and Entra SSH roles

**Variable:** `LAB_SSH_PUBLIC_KEY` (public key, not secret).

**No other secret is needed:** no client secret, no email address (budget alerts go to the Owner role).

```bash
gh secret set AZURE_CLIENT_ID --body "<client-id>"        # likewise the other three
gh variable set LAB_SSH_PUBLIC_KEY --body "$(cat ~/.ssh/iot-lab_ed25519.pub)"
```

**Branch protection** on `main` requires the `what-if` check.

**Actions are pinned by commit SHA** (tag in a comment): `actions/checkout` v7.0.1 and `azure/login` v3.1.0, both on the Node.js 24 runtime. v4 and v2 ran on Node.js 20, which GitHub deprecated. Neither major bump changes behaviour for this workflow: checkout v7 only blocks fork checkouts under `pull_request_target`/`workflow_run`, and login v3's only change was the Node upgrade.

**The broker-external layer is checked only while the cluster is connected,** in what-if as well as deploy. Its resources sit on the custom location, and ARM's preflight asks the cluster: with the edge deallocated, what-if fails with `PreflightValidationFailed - Cannot connect to the hybrid connection because no agent is connected in the target arc resource`. Found on the first PR after session 3 (that PR passed only because the VM was up).

**A deploy right after a VM start has to wait.** The lab VM runs without its guest agent, so Azure keeps it in `Updating` for about 25 minutes after a start, although it works. In that time the VM reports no disk type, and the `lab` layer fails with `Managed disk storage account type change through Virtual Machine ... is not allowed`. Nothing is changed by the failure. Seen on 2026-12-12; the deploy job now waits until the VM has settled.

**Public logs carry no ids.** Run logs of a public repository are public. The what-if job prints only, per layer, each change kind and the resource type/name:
- the resource id is cut after its last `/providers/`;
- GUID-shaped segments are replaced with `<guid>`;
- `Ignore` entries and property-level diffs are dropped.

Both jobs also register `::add-mask::` for the client and principal ids of every managed identity in the lab resource group. The subscription, tenant, CI client and operator ids are GitHub secrets, so they're masked already. The full what-if output is **not** kept as an artifact: artifacts of a public repository can be downloaded by any signed-in GitHub user. For the property-level diff, run `scripts/deploy.sh <layer> --what-if-only` locally.
