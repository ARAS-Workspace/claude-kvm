# CI/CD

> [!NOTE]
> **Archived with Claude KVM v2.0.12.** These workflows no longer run. They were moved out of `.github/workflows` into [`workflows/`](workflows) beside this file, and are kept as the record of how the first generation was tested and published. The `readme-formatter` used by the publish workflow is in [`scripts/readme-formatter`](scripts/readme-formatter). The macOS workflows checked out the [`archive/test-e2e-mac`](https://github.com/ARAS-Workspace/claude-kvm/tree/archive/test-e2e-mac) branch, the former `test/e2e/mac`; its README and scenario prompts are also on this branch, in [`test/mac`](../../../test/mac). The persisted artifacts of the test runs remain on the [`press-kit`](https://github.com/ARAS-Workspace/claude-kvm/tree/press-kit/artifacts) branch.

## Integration Tests

| Workflow                                                                             | Trigger | Runner                | Output                                 |
|--------------------------------------------------------------------------------------|---------|-----------------------|----------------------------------------|
| [`integration-test.yml`](workflows/integration-test.yml)                             | manual  | macos-26 + DO droplet | `test-artifacts`                       |
| [`mac-integration-test.yml`](workflows/mac-integration-test.yml)                     | manual  | macos-26              | `test-artifacts-mac`                   |
| [`mac-calculator-test.yml`](workflows/mac-calculator-test.yml)                       | manual  | macos-26              | `test-artifacts-calculator`            |
| [`mac-scientific-calculator-test.yml`](workflows/mac-scientific-calculator-test.yml) | manual  | macos-26              | `test-artifacts-scientific-calculator` |
| [`mac-chess-test.yml`](workflows/mac-chess-test.yml)                                 | manual  | macos-26              | `test-artifacts-chess`                 |
| [`mac-chess-direct-test.yml`](workflows/mac-chess-direct-test.yml)                   | manual  | macos-26              | `test-artifacts-chess-direct`          |
| [`mac-drag-drop-test.yml`](workflows/mac-drag-drop-test.yml)                         | manual  | macos-26              | `test-artifacts-drag-drop`             |
| [`mac-safari-browsing-test.yml`](workflows/mac-safari-browsing-test.yml)             | manual  | macos-26              | `test-artifacts-safari-browsing`       |
| [`mac-install-phantom-test.yml`](workflows/mac-install-phantom-test.yml)             | manual  | macos-26              | `test-artifacts-install-phantom`       |

## Asset Generation

| Workflow                                                                     | Trigger         | Runner        | Output                   |
|------------------------------------------------------------------------------|-----------------|---------------|--------------------------|
| [`generate-demo-assets.yml`](workflows/generate-demo-assets.yml)             | manual (run_id) | ubuntu-latest | Demo GIF/MP4 → press-kit |
| [`generate-demo-assets-mac.yml`](workflows/generate-demo-assets-mac.yml)     | manual (run_id) | ubuntu-latest | Demo GIF/MP4 → press-kit |
| [`generate-test-assets-chess.yml`](workflows/generate-test-assets-chess.yml) | manual          | ubuntu-latest | Test assets → press-kit  |

## Publish & Deploy

| Workflow                                                   | Trigger                    | Runner        | Output                           |
|------------------------------------------------------------|----------------------------|---------------|----------------------------------|
| [`publish.yml`](workflows/publish.yml)                     | manual (patch/minor/major) | ubuntu-latest | npm publish (OIDC) + git tag     |
| [`persist-artifacts.yml`](workflows/persist-artifacts.yml) | manual (run_id)            | ubuntu-latest | Zip artifacts → press-kit branch |

## Repository Management

| Workflow                                           | Trigger                        | Runner        | Output                 |
|----------------------------------------------------|--------------------------------|---------------|------------------------|
| [`auto-close-pr.yml`](workflows/auto-close-pr.yml) | `pull_request_target` (opened) | ubuntu-latest | Close unauthorized PRs |
