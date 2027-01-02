---
title: Development
description: Run the module's unit and integration tests.
---

The module has two test suites. Both are run through the [Makefile](https://github.com/pascalinthecloud/terraform-module-cnpg-database/blob/main/Makefile).

## Unit tests

`terraform test` or `tofu test` with a mocked Kubernetes provider, in [tests/unit](https://github.com/pascalinthecloud/terraform-module-cnpg-database/tree/main/tests/unit). They check every input validation and the exact shape of the generated manifests, including that unset options are left out. They need no cluster and run in seconds.

```sh
make test-unit            # TF=terraform or TF=tofu
```

## Integration tests

Go and [Terratest](https://terratest.gruntwork.io/) against a local [kind](https://kind.sigs.k8s.io/) cluster, in [tests/integration](https://github.com/pascalinthecloud/terraform-module-cnpg-database/tree/main/tests/integration). The kind cluster runs CloudNativePG, the Barman Cloud Plugin, cert-manager, the External Secrets Operator, the PodMonitor CRD and an S3-compatible object store ([versitygw](https://github.com/versity/versitygw)).

```sh
make kind-up              # needs Docker; kubeconfig goes to .kind/kubeconfig
make test-integration     # RUN=TestRecovery for one test, KEEP_ON_FAILURE=1 to debug
make kind-down
```

Every scenario runs in its own namespace, checks the result in Kubernetes and in PostgreSQL, and requires an empty plan after each apply. The scenarios cover:

- databases and secrets
- login with client certificates, their copy in other namespaces, and switching an owner to a certificate and back
- day-2 changes: parameters, extensions, password rotation, reclaim policies, scaling
- every optional cluster setting, set and removed again
- a PostgreSQL minor upgrade
- the backup path from in-tree to plugin to disabled
- a full restore and every kind of recovery target
- an upgrade from the last release, which must not change existing objects
- rotated and revoked S3 keys, retention on backdated backups, and manual changes (drift)

### Operator upgrade

Upgrading the operator affects the whole kind cluster, so that test only runs on request, on a cluster with the older version:

```sh
CNPG_VERSION=1.30.3 make kind-up
make test-integration RUN=TestOperatorUpgrade OPERATOR_UPGRADE_TO=1.31.0
```

The versions of the test environment are pinned in [tests/versions.sh](https://github.com/pascalinthecloud/terraform-module-cnpg-database/blob/main/tests/versions.sh).

## Documentation

The site in `docs/` is built with [Astro Starlight](https://starlight.astro.build/). Preview it locally:

```sh
cd docs
npm ci
npm run dev
```

The [Inputs](../reference/inputs/) and [Outputs](../reference/outputs/) pages are written by hand. A check compares them with the module: every input field and output must be listed with the right type and sensitivity, and nothing that no longer exists. Run it after changing `variables.tf` or `outputs.tf`:

```sh
make docs-check
```

## CI

[The test workflow](https://github.com/pascalinthecloud/terraform-module-cnpg-database/blob/main/.github/workflows/tests.yaml) runs the unit tests with Terraform and OpenTofu, and the integration tests against the last two CloudNativePG minor releases, an operator upgrade between them, and the oldest supported Terraform and Kubernetes provider versions.

[The docs workflow](https://github.com/pascalinthecloud/terraform-module-cnpg-database/blob/main/.github/workflows/docs.yaml) runs the reference check and builds the site on pull requests, and deploys it from `main`.

## Releases

[release-please](https://github.com/googleapis/release-please) reads the commit messages on `main` and keeps a release PR open with the next version, the changelog and the updated `?ref=` in the examples. Merging that PR creates the tag and publishes the release.

- The version follows the [commit type](https://www.conventionalcommits.org/): `fix:` raises the patch version, `feat:` and breaking changes (`feat!:`) the minor version while the module is at 0.x. Other types don't start a release.
- The checks of the release PR only start after **Approve workflows to run**.
- A published tag can't be moved or deleted, but the release notes can still be edited. Add upgrade instructions there.
