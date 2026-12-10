# Camunda Hub Catalog — example asset repository

This is a template repository for publishing reusable **element templates** to the
[Camunda Hub Catalog](https://docs.camunda.io/docs/components/hub/organization/manage-catalog/manage-catalog/).

A [GitHub Actions workflow](.github/workflows/sync-catalog.yml) submits the
templates in this repository to the Hub Catalog whenever you push to `main`. The
submission represents the **complete desired state** of the Catalog for this
repository: assets in this repository are published or updated, and any asset
that is no longer present is unpublished.

Each submission is scoped to a **source** (the `owner/repo` name of this
repository). The Catalog unpublishes only the missing assets of this source.
Assets that other repositories ingested with a different source stay untouched.
See [Multiple repositories](#multiple-repositories).

Use it as a starting point: clone or use it as a template, replace the example
assets with your own, configure the required secrets, and push.

## Repository layout

Each asset lives in its own directory containing exactly two files:

```
.
├── Global/
├── None/
├── Scope A/
├── Scope B/
├── scripts/
│   ├── sync-catalog.sh        # discovers assets and calls the Catalog API
│   └── check-versions.sh      # fails a PR when a changed template is not re-versioned
└── .github/workflows/
    ├── sync-catalog.yml        # runs the sync on every push to main
    └── check-versions.yml      # runs the version check on every pull request
```

- **`README.md`** — YAML frontmatter plus a Markdown description. The frontmatter
  must include a `template:` field that names the `.json` file in the same
  directory. `category` and `tags` are optional and power search and filtering in
  the Catalog. The Markdown body is shown as the asset description.
- **Element template (`.json`)** — the element template descriptor. Its `id` and
  `version` fields are authoritative for the asset's identity and version. The
  asset name, short description, and icon are read from this file, not the
  frontmatter.

This branch contains four example assets for workspace scope verification. Replace
`<WORKSPACE_A_ID>` in `Scope A/README.md` and `<WORKSPACE_B_ID>` in
`Scope B/README.md` with the IDs of two different workspaces. Leave `Global` and
`None` unchanged. `Global` has no workspace restriction. `None` uses an unknown
workspace ID to test the ingestion warning.

## Setup

### 1. Create client credentials

Create credentials with the **Camunda Hub API** permissions `create` and `update`
(the ingestion endpoint requires both). To delete assets, also grant `delete`.

- **SaaS:** In Camunda Hub, go to **Organization > Administration API > Create API
  Client**, grant access to the **Camunda Hub API**, and copy the client ID and
  secret. See the
  [SaaS authentication guide](https://docs.camunda.io/docs/apis-tools/hub-api-saas/authentication/).
- **Self-Managed:** Add an M2M application in Management Identity, grant it access
  to the **Camunda Hub API**, and copy the client ID and secret. See the
  [Self-Managed authentication guide](https://docs.camunda.io/docs/apis-tools/hub-api-sm/authentication/).

### 2. Add repository secrets

In **Settings > Secrets and variables > Actions**, add:

| Secret                          | Description                      |
| ------------------------------- | -------------------------------- |
| `CAMUNDA_CONSOLE_CLIENT_ID`     | OAuth client ID from step 1.     |
| `CAMUNDA_CONSOLE_CLIENT_SECRET` | OAuth client secret from step 1. |

### 3. Configure the environment URLs

The workflow defaults to **SaaS**. For Self-Managed, edit the `env` block in
[`.github/workflows/sync-catalog.yml`](.github/workflows/sync-catalog.yml):

| Variable                         | SaaS                                         | Self-Managed                                            |
| -------------------------------- | -------------------------------------------- | ------------------------------------------------------- |
| `CAMUNDA_OAUTH_URL`              | `https://login.cloud.camunda.io/oauth/token` | `<your-identity>/protocol/openid-connect/token`         |
| `CAMUNDA_CONSOLE_OAUTH_AUDIENCE` | `api.cloud.camunda.io`                       | _(leave unset — Management Identity adds the `web-modeler-public-api` audience)_ |
| `CAMUNDA_HUB_BASE_URL`           | `https://hub.cloud.camunda.io`               | your Hub API base URL (default `http://localhost:8088`) |

The workflow also sets `CAMUNDA_CATALOG_SOURCE` to the `owner/repo` name of the
repository. See [Multiple repositories](#multiple-repositories).

### 4. Push

Commit and push to `main`, or run the **Sync Catalog** workflow manually from the
**Actions** tab. The script prints the number of assets submitted and fails the
job if the Catalog API rejects the submission.

## Multiple repositories

The `source` attribute scopes each submission to the repository that sends it.
The default is the `owner/repo` name of the repository. This lets you publish
assets from more than one repository into the same Catalog:

- A sync unpublishes only the missing assets of its own source. Assets of other
  sources stay untouched.
- An asset whose template `id` exists in another source moves to the ingested
  source. This makes a source rename or a mono-repo split a safe hand-over: the
  last successful sync wins.

To change the scope, set `CAMUNDA_CATALOG_SOURCE` in the workflow `env` block
or when you run the script locally. Set it to an empty value to ingest without
a source.

## Run locally

You can run the sync from your machine. The script defaults to the **SaaS** URLs
and the `owner/repo` name of the `origin` remote, so only the client credentials
are required:

```bash
export CAMUNDA_CONSOLE_CLIENT_ID="<client-id>"
export CAMUNDA_CONSOLE_CLIENT_SECRET="<client-secret>"

bash scripts/sync-catalog.sh
```

For Self-Managed, additionally set `CAMUNDA_OAUTH_URL` and `CAMUNDA_HUB_BASE_URL`
to your installation's values and set `CAMUNDA_CONSOLE_OAUTH_AUDIENCE` to an empty
value (see the table in [step 3](#3-configure-the-environment-urls)).

Requires `bash`, `curl`, and `jq`.

## Versioning

When you change a template's content, increment its `version` field. The Catalog
rejects a changed template whose `version` is not greater than the latest stored
version. If the content is unchanged, the version may stay the same and no new
version is created.

To catch a missing bump before it reaches the Catalog, the
[`check-versions.yml`](.github/workflows/check-versions.yml) workflow runs on
every pull request. For each changed template, it compares the content (excluding
`version`) against the base branch and fails the check when the content changed
but the `version` did not increase. README-only changes do not require a bump.

Run the same check locally against your default branch:

```bash
bash scripts/check-versions.sh origin/main
```

For the rare case where you intentionally change content without bumping the
version, add the `skip-version-check` label to the pull request to bypass the
check.
