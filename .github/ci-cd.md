# CI/CD

Workflows on `main`. The daemon's own workflows are on the `daemon-tool` branch: `build-daemon.yml` on every push, `daemon-staging.yml` and `daemon-release.yml` for the signed package, `e2e-chaos.yml` and `e2e-agent.yml` against a real Mac.

| Workflow            | Trigger                        | Runner        | Output                       |
|---------------------|--------------------------------|---------------|------------------------------|
| `publish.yml`       | manual (patch/minor/major)     | ubuntu-latest | npm publish (OIDC) + git tag |
| `auto-close-pr.yml` | `pull_request_target` (opened) | ubuntu-latest | Close unauthorized PRs       |
